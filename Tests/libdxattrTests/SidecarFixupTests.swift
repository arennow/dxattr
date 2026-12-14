import Dirs
import Foundation
@testable import libdxattr
import SystemPackage
import Testing

struct SidecarFixupTests {
	private func renamed(_ fs: any FilesystemInterface, parent: String = "/", directory: Bool = false, newName: String = "new") throws -> SidecarRename {
		let base = FilePath(parent)
		var node: any Node = directory ? try fs.createDir(at: base.appending("old")) : try fs.createFile(at: base.appending("old"))
		let id: UUID
		do {
			var focus = FocusNode(node: node)
			try focus.setDXAttr(name: "key", value: "value")
			id = try #require(focus.fnMatchupsIfAny()?.matchupID)
		}
		try node.rename(to: newName)
		return try SidecarRename(nodePath: node.path.string, sidecarPath: base.appending("._old.dxattrs").string, matchupID: id)
	}

	@Test(arguments: [false, true])
	func scanAndRepair(directory: Bool) throws {
		let fs = MockFSInterface()
		let entry = try self.renamed(fs, directory: directory)
		let service = SidecarFixup(fs: fs)
		let source = try fs.file(at: FilePath(entry.sidecarPath))
		let original = try source.contents()
		let originalXattrs = try fs.node(at: FilePath(entry.nodePath)).extendedAttributeNames()
		let result = service.scan(roots: [(try fs.rootDir), (try fs.rootDir)])
		#expect(result.entries == [entry])
		#expect(!result.hasFailures)
		#expect(try source.contents() == original)
		#expect(try fs.node(at: FilePath(entry.nodePath)).extendedAttributeNames() == originalXattrs)
		#expect(service.verify(entries: result.entries).entries == [entry])
		#expect(service.apply(entries: result.entries).entries == [entry])
		#expect(fs.nodeType(at: FilePath(entry.sidecarPath)) == nil)
		#expect(try fs.file(at: FilePath(entry.destinationPath)).contents() == original)
		var focus = FocusNode(node: try fs.node(at: FilePath(entry.nodePath)))
		#expect(try focus.dxattrValue(for: "key") as String? == "value")
		#expect(service.scan(roots: [(try fs.rootDir)]).entries.isEmpty)
		let again = service.apply(entries: [entry])
		#expect(!again.hasFailures)
		#expect(again.entries.isEmpty)
		#expect(again.diagnostics.count == 1)
	}

	@Test
	func nestedHiddenAndUnmatched() throws {
		let fs = MockFSInterface()
		let directory = try fs.createDir(at: "/.hidden")
		let entry = try self.renamed(fs, parent: "/.hidden", newName: ".new\n\t😀")
		_ = try fs.createFile(at: "/ordinary")
		try fs.createFile(at: "/unmatched").setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: UUID().uuidString)
		_ = try fs.createSymlink(at: "/link", to: "/.hidden")
		let result = SidecarFixup(fs: fs).scan(roots: [directory, (try fs.rootDir)])
		#expect(result.entries == [entry])
		#expect(!result.hasFailures)
		let encoded = try JSONEncoder().encode(entry)
		#expect(try JSONDecoder().decode(SidecarRename.self, from: encoded) == entry)
	}

	@Test(arguments: [FocusNode.matchupIDXAttrName, FocusNode.smbMatchupIDXAttrName])
	func xattrEncodings(name: String) throws {
		let fs = MockFSInterface()
		let entry = try self.renamed(fs)
		let node = try fs.node(at: FilePath(entry.nodePath))
		try node.removeExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred)
		try node.setExtendedAttribute(named: name, to: entry.matchupID.uuidString + (name == FocusNode.smbMatchupIDXAttrName ? "\0" : ""))
		#expect(SidecarFixup(fs: fs).scan(roots: [(try fs.rootDir)]).entries == [entry])
	}

	@Test(arguments: [false, true])
	func ambiguity(sidecars: Bool) throws {
		let fs = MockFSInterface()
		let entry = try self.renamed(fs)
		try fs.node(at: FilePath(sidecars ? entry.sidecarPath : entry.nodePath)).copy(to: sidecars ? "/._duplicate.dxattrs" : "/duplicate")
		let result = SidecarFixup(fs: fs).scan(roots: [(try fs.rootDir)])
		#expect(result.entries.isEmpty)
		#expect(result.hasFailures)
	}

	@Test
	func conflictAndStaleBatch() throws {
		let fs = MockFSInterface()
		let entry = try self.renamed(fs)
		let other = try fs.createDir(at: "/other")
		let valid = try self.renamed(fs, parent: other.path.string)
		let occupied = try fs.createFile(at: FilePath(entry.destinationPath))
		try occupied.replaceContents("keep me")
		let service = SidecarFixup(fs: fs)
		let result = service.apply(entries: [entry, valid, valid])
		#expect(result.hasFailures)
		#expect(result.entries == [valid])
		#expect(try occupied.stringContents() == "keep me")
		try occupied.delete()
		try fs.node(at: FilePath(entry.nodePath)).setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: UUID().uuidString)
		#expect(service.apply(entries: [entry]).hasFailures)
		#expect(fs.nodeType(at: FilePath(entry.sidecarPath)) == .file)
	}

	@Test
	func corruptionPreservesSourcesAndReplayIgnoresUnrelatedFiles() throws {
		let fs = MockFSInterface()
		let entry = try self.renamed(fs)
		let corrupt = try fs.createFile(at: "/._broken.dxattrs")
		try corrupt.replaceContents("not sqlite")
		let service = SidecarFixup(fs: fs)
		let result = service.scan(roots: [(try fs.rootDir)])
		#expect(result.hasFailures)
		#expect(result.entries.isEmpty)
		#expect(try corrupt.stringContents() == "not sqlite")
		#expect(service.verify(entries: [entry]).entries == [entry])
		#expect(service.apply(entries: [entry]).entries == [entry])
	}

	@Test
	func rejectsConflictingAndInvalidRecords() throws {
		let fs = MockFSInterface()
		let entry = try self.renamed(fs)
		let conflict = try SidecarRename(nodePath: entry.nodePath, sidecarPath: "/._other.dxattrs", matchupID: entry.matchupID)
		let service = SidecarFixup(fs: fs)
		#expect(service.apply(entries: [entry, conflict]).entries.isEmpty)
		for nodePath in ["relative", "/../new", "/new\0extra"] {
			#expect(throws: (any Error).self) {
				try SidecarRename(nodePath: nodePath, sidecarPath: entry.sidecarPath, matchupID: entry.matchupID)
			}
		}
		#expect(fs.nodeType(at: FilePath(entry.sidecarPath)) == .file)
	}

	@Test
	func missingAndEmptySidecarsPreserveUUIDs() throws {
		let fs = MockFSInterface()
		let file = try fs.createFile(at: "/missing")
		let id = UUID().uuidString
		try file.setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: id)
		let service = SidecarFixup(fs: fs)
		#expect(!service.scan(roots: [(try fs.rootDir)]).hasFailures)
		#expect(try file.extendedAttributeString(named: FocusNode.matchupIDXAttrNames.preferred) == id)
		let empty = try fs.createFile(at: "/._missing.dxattrs")
		try empty.replaceContents(Data())
		#expect(service.scan(roots: [(try fs.rootDir)]).hasFailures)
		#expect(try empty.contents().isEmpty)
		#expect(try file.extendedAttributeString(named: FocusNode.matchupIDXAttrNames.preferred) == id)
	}

	@Test
	func readOnlyDirectoryAndStaleSource() throws {
		let fs = MockFSInterface()
		let entry = try self.renamed(fs)
		let node = try fs.node(at: FilePath(entry.nodePath))
		let originalMatchupID = try #require(try node.extendedAttributeString(named: FocusNode.matchupIDXAttrNames.preferred))
		let service = SidecarFixup(fs: fs)
		try fs.setWritableForTesting(at: fs.rootDir, writable: false)
		#expect(service.scan(roots: [(try fs.rootDir)]).entries == [entry])
		#expect(service.apply(entries: [entry]).hasFailures)
		try fs.setWritableForTesting(at: fs.rootDir, writable: true)
		try fs.file(at: FilePath(entry.sidecarPath)).delete()
		#expect(service.verify(entries: [entry]).hasFailures)
		#expect(try node.extendedAttributeString(named: FocusNode.matchupIDXAttrNames.preferred) == originalMatchupID)
	}

	@Test
	func realFilesystemReadOnlyAndRename() throws {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
		defer { try? FileManager.default.removeItem(at: url) }
		let fs = RealFSInterface()
		let directory = try fs.dir(at: FilePath(url.path))
		let entry = try self.renamed(fs, parent: url.path)
		let source = try fs.file(at: FilePath(entry.sidecarPath))
		let original = try source.contents()
		let service = SidecarFixup(fs: fs)
		let scan = service.scan(roots: [directory])
		#expect(scan.entries.count == 1, "\(scan.diagnostics.map { $0.message })")
		#expect(try source.contents() == original)
		_ = try fs.createSymlink(at: FilePath(entry.destinationPath), to: "/nonexistent-dxattr-target")
		#expect(service.apply(entries: [entry]).hasFailures)
		#expect(try source.contents() == original)
		#expect(throws: (any Error).self) {
			try FileManager.default.moveItem(atPath: entry.sidecarPath, toPath: entry.destinationPath)
		}
		#expect(try source.contents() == original)
		try FileManager.default.removeItem(atPath: entry.destinationPath)
		let result = service.apply(entries: [entry])
		#expect(!result.hasFailures)
		#expect(result.entries == [entry])
		#expect(try fs.file(at: FilePath(entry.destinationPath)).contents() == original)
	}
}
