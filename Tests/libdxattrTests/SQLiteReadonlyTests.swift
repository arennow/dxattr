import CSQLite
import Dirs
import Foundation
@testable import libdxattr
import SystemPackage
import Testing

struct SQLiteReadonlyTests {
	@Test
	func readOnlyOpenDoesNotCreateMissingFiles() {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		#expect(throws: SQLiteErrorCode.cantOpen) { _ = try SQLiteInterface(path: url.path, readOnly: true) }
		#expect(!FileManager.default.fileExists(atPath: url.path))
	}

	@Test
	func readsMetadataWithoutLoadingLargeAttributeValues() throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
		defer { try? FileManager.default.removeItem(at: directory) }
		let url = directory.appendingPathComponent("._large #?.dxattrs")
		let id = UUID()
		do {
			let db = try SQLiteInterface(path: url.path)
			try db.execute(query: """
			CREATE TABLE matchups (key TEXT PRIMARY KEY, value BLOB) WITHOUT ROWID;
			INSERT INTO matchups VALUES ('matchupID', '\(id.uuidString)');
			CREATE TABLE attrs (name TEXT PRIMARY KEY, value BLOB) WITHOUT ROWID;
			INSERT INTO attrs VALUES ('large', zeroblob(67108864));
			""")
		}
		let originalAttributes = try FileManager.default.attributesOfItem(atPath: url.path)
		do {
			let db = try SQLiteInterface(path: url.path, readOnly: true)
			#expect(sqlite3_db_readonly(db.db, "main") == 1)
			#expect(URL(fileURLWithPath: String(cString: sqlite3_db_filename(db.db, "main"))).resolvingSymlinksInPath() == url.resolvingSymlinksInPath())
			let statement = try SQLitePreparedStatement(db: db.db, statementStr: "SELECT value FROM matchups WHERE key = 'matchupID';")
			#expect(try statement.step() == .row)
			#expect(try statement.columnText(at: 0) == id.uuidString)
			var cacheBytes: CInt = 0
			var highWater: CInt = 0
			#expect(sqlite3_db_status(db.db, SQLITE_DBSTATUS_CACHE_USED, &cacheBytes, &highWater, 0) == SQLITE_OK)
			#expect(cacheBytes < 1_048_576)
			#expect(throws: SQLiteErrorCode.readOnly) { try db.execute(query: "DELETE FROM attrs;") }
		}
		let fs = RealFSInterface()
		let node = try fs.createFile(at: FilePath(directory.appendingPathComponent("renamed").path))
		try node.setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: id.uuidString)
		let service = SidecarFixup(fs: fs)
		let scan = service.scan(roots: [try fs.dir(at: FilePath(directory.path))])
		#expect(!scan.hasFailures)
		#expect(scan.entries.count == 1)
		#expect(service.verify(entries: scan.entries).entries == scan.entries)
		let finalAttributes = try FileManager.default.attributesOfItem(atPath: url.path)
		#expect(finalAttributes[.size] as? UInt64 == originalAttributes[.size] as? UInt64)
		#expect(finalAttributes[.modificationDate] as? Date == originalAttributes[.modificationDate] as? Date)
		for suffix in ["-journal", "-wal", "-shm"] {
			#expect(!FileManager.default.fileExists(atPath: url.path + suffix))
		}
	}
}
