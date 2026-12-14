import Dirs
import Foundation
import SystemPackage

private func isSidecarName(_ name: String) -> Bool {
	name.hasPrefix("._") && name.hasSuffix(".dxattrs") && name.count > "._.dxattrs".count
}

private struct Invalid: Error, CustomStringConvertible {
	let description: String
	init(_ description: String) { self.description = description }
}

/// A saved repair. The destination is always derived from the current node name.
public struct SidecarRename: Codable, Hashable, Sendable {
	public let nodePath: String
	public let sidecarPath: String
	public let matchupID: UUID

	public init(nodePath: String, sidecarPath: String, matchupID: UUID) throws {
		self.nodePath = nodePath
		self.sidecarPath = sidecarPath
		self.matchupID = matchupID
		try self.validatePaths()
	}

	public init(from decoder: any Decoder) throws {
		let values = try decoder.container(keyedBy: CodingKeys.self)
		let nodePath = try values.decode(String.self, forKey: .nodePath)
		let sidecarPath = try values.decode(String.self, forKey: .sidecarPath)
		let matchupID = try values.decode(UUID.self, forKey: .matchupID)
		do {
			try self.init(nodePath: nodePath, sidecarPath: sidecarPath, matchupID: matchupID)
		} catch {
			throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: String(describing: error)))
		}
	}

	private func validatePaths() throws {
		let node = FilePath(self.nodePath)
		let sidecar = FilePath(self.sidecarPath)
		guard node.isAbsolute,
			  sidecar.isAbsolute,
			  node.lastComponent != nil,
			  !self.nodePath.utf8.contains(UInt8(ascii: "\0")),
			  !self.sidecarPath.utf8.contains(UInt8(ascii: "\0")),
			  FilePath.normalizeRelativeComponents(of: node) == node,
			  FilePath.normalizeRelativeComponents(of: sidecar) == sidecar,
			  node.removingLastComponent() == sidecar.removingLastComponent(),
			  isSidecarName(sidecar.lastComponent?.string ?? ""),
			  !isSidecarName(node.lastComponent?.string ?? ""),
			  self.sidecarPath != self.destinationPath
		else { throw Invalid("Expected distinct, normalized absolute node and sidecar paths in the same directory") }
	}

	public var destinationPath: String {
		let node = FilePath(self.nodePath)
		return node.removingLastComponent().appending(FocusNode.sidecarName(for: node.lastComponent?.string ?? "")).string
	}
}

public struct SidecarFixup {
	public struct Diagnostic: Sendable {
		public let path: String
		public let message: String
		public let isFailure: Bool
	}

	public struct Result: Sendable {
		public var entries: [SidecarRename] = []
		public var diagnostics: [Diagnostic] = []
		public var hasFailures: Bool { self.diagnostics.contains { $0.isFailure } }

		mutating func report(_ path: String, _ message: String, failure: Bool = true) {
			self.diagnostics.append(Diagnostic(path: path, message: message, isFailure: failure))
		}
	}

	private let fs: any FilesystemInterface

	public init(fs: any FilesystemInterface = RealFSInterface()) {
		self.fs = fs
	}

	private func nodeID(_ node: any Node) throws -> UUID? {
		let focus = FocusNode(node: node)
		return try focus.fnMatchupsIfAny()?.matchupID
	}

	/// Query only the matchup row through SQLite's read-only, file-backed access.
	/// Attribute values stay on disk; no schema preparation or cleanup is run.
	private func sidecarID(_ file: File) throws -> UUID? {
		let db: SQLiteInterface
		if file.fs is MockFSInterface {
			// Mock files exist only as serialized data, not as native SQLite files.
			db = try SQLiteInterface(path: ":memory:")
			try db.deserialize(from: file.contents(), readOnly: true)
		} else if file.fs is RealFSInterface {
			db = try SQLiteInterface(path: file.path.string, readOnly: true)
		} else {
			throw Invalid("Reading sidecars is unsupported by this filesystem interface")
		}
		let stmt = try SQLitePreparedStatement(db: db.db, statementStr: "SELECT value FROM matchups WHERE key = 'matchupID';")
		guard try stmt.step() == .row else { return nil }
		let data = try stmt.columnBlob(at: 0)
		guard let string = String(data: data, encoding: .utf8), let id = UUID(uuidString: string) else {
			throw Invalid("Invalid sidecar matchup UUID")
		}
		return id
	}

	private struct DirectoryMatchups {
		var nodes: [UUID: [String]] = [:]
		var sidecars: [UUID: [String]] = [:]
	}

	/// Recursively inspect each directory once; match only among its immediate children.
	public func scan(roots: [Dir]) -> Result {
		var result = Result()
		var visited = Set<String>() // Membership tracking for overlapping roots.
		var pending = roots // Array used as a LIFO stack for depth-first traversal.
		while let supplied = pending.popLast() {
			do {
				let directory = try self.fs.dir(at: supplied.realpath())
				guard visited.insert(directory.path.string).inserted else { continue }
				let children = try directory.children()
				pending.append(contentsOf: children.directories)
				guard let matchups = self.indexMatchups(in: children, result: &result) else { continue }
				self.matchSidecars(in: directory, matchups: matchups, result: &result)
			} catch {
				result.report(supplied.path.string, String(describing: error))
			}
		}
		result.entries = Self.sorted(result.entries)
		return result
	}

	private func indexMatchups(in children: Children, result: inout Result) -> DirectoryMatchups? {
		var matchups = DirectoryMatchups()
		var complete = true
		for node in children {
			guard node.nodeType == .file || node.nodeType == .dir else { continue }
			do {
				if let file = node as? File, isSidecarName(node.name) {
					if let id = try self.sidecarID(file) { matchups.sidecars[id, default: []].append(node.path.string) }
				} else if let id = try self.nodeID(node) {
					matchups.nodes[id, default: []].append(node.path.string)
				}
			} catch {
				complete = false
				result.report(node.path.string, String(describing: error))
			}
		}
		// Failed inspections could conceal duplicate UUIDs. The caller still
		// descends into subdirectories, but cannot infer uniqueness here.
		return complete ? matchups : nil
	}

	private func matchSidecars(in directory: Dir, matchups: DirectoryMatchups, result: inout Result) {
		for (id, paths) in matchups.nodes {
			guard let databases = matchups.sidecars[id] else { continue }
			guard paths.count == 1, databases.count == 1 else {
				result.report(directory.path.string, "Ambiguous matchup UUID \(id): \(paths.count) nodes, \(databases.count) sidecars")
				continue
			}
			let node = FilePath(paths[0])
			let destination = node.removingLastComponent().appending(FocusNode.sidecarName(for: node.lastComponent!.string))
			guard databases[0] != destination.string else { continue }
			do {
				let entry = try SidecarRename(nodePath: paths[0], sidecarPath: databases[0], matchupID: id)
				if self.fs.nodeType(at: destination) != nil {
					result.report(entry.destinationPath, "Destination is occupied")
				} else {
					result.entries.append(entry)
				}
			} catch {
				result.report(paths[0], String(describing: error))
			}
		}
	}

	private static func sorted(_ entries: some Sequence<SidecarRename>) -> [SidecarRename] {
		Set(entries).sorted {
			if $0.nodePath != $1.nodePath { return $0.nodePath < $1.nodePath }
			if $0.sidecarPath != $1.sidecarPath { return $0.sidecarPath < $1.sidecarPath }
			return $0.matchupID.uuidString < $1.matchupID.uuidString
		}
	}

	private func verifyOne(_ entry: SidecarRename) throws -> Bool {
		guard let kind = self.fs.nodeType(at: FilePath(entry.nodePath)), kind == .file || kind == .dir else {
			throw Invalid("Node is missing or is not a regular file or directory")
		}
		guard try self.nodeID(self.fs.node(at: FilePath(entry.nodePath))) == entry.matchupID else {
			throw Invalid("Node matchup UUID changed or is missing")
		}
		if self.fs.nodeType(at: FilePath(entry.sidecarPath)) == nil {
			if self.fs.nodeType(at: FilePath(entry.destinationPath)) == .file,
			   try self.sidecarID(self.fs.file(at: FilePath(entry.destinationPath))) == entry.matchupID
			{
				return false
			}
			throw Invalid("Source sidecar is missing")
		}
		guard self.fs.nodeType(at: FilePath(entry.sidecarPath)) == .file,
			  try self.sidecarID(self.fs.file(at: FilePath(entry.sidecarPath))) == entry.matchupID
		else {
			throw Invalid("Source sidecar type or matchup UUID changed")
		}
		guard self.fs.nodeType(at: FilePath(entry.destinationPath)) == nil else {
			throw Invalid("Destination is occupied")
		}
		return true
	}

	/// Verify only listed members; never enumerate a directory during replay.
	public func verify(entries: [SidecarRename]) -> Result { self.process(entries: entries, fix: false) }
	public func apply(entries: [SidecarRename]) -> Result { self.process(entries: entries, fix: true) }

	private func process(entries: [SidecarRename], fix: Bool) -> Result {
		var result = Result()
		let unique = Self.sorted(entries)
		let sources = Dictionary(grouping: unique, by: \.sidecarPath)
		let destinations = Dictionary(grouping: unique, by: \.destinationPath)
		for entry in unique {
			do {
				guard sources[entry.sidecarPath]?.count == 1,
					  destinations[entry.destinationPath]?.count == 1,
					  sources[entry.destinationPath] == nil,
					  destinations[entry.sidecarPath] == nil
				else {
					throw Invalid("Conflicting records reuse a source or destination")
				}
				guard try self.verifyOne(entry) else {
					result.report(entry.nodePath, "Already repaired", failure: false)
					continue
				}
				if fix { try self.rename(entry) }
				result.entries.append(entry)
			} catch {
				result.report(entry.nodePath, String(describing: error))
			}
		}
		return result
	}

	private func rename(_ entry: SidecarRename) throws {
		if self.fs is MockFSInterface {
			var file = try self.fs.file(at: FilePath(entry.sidecarPath))
			try file.rename(to: FilePath(entry.destinationPath).lastComponent!.string)
			return
		}
		guard self.fs is RealFSInterface else { throw Invalid("Non-destructive renaming is unsupported by this filesystem interface") }
		// FileManager.moveItem is documented to fail if the destination already
		// exists. Use it directly rather than Dirs.move, which removes an
		// occupied destination before moving the source.
		// https://developer.apple.com/documentation/foundation/filemanager/moveitem(atpath:topath:)
		try FileManager.default.moveItem(atPath: entry.sidecarPath,
										 toPath: entry.destinationPath)
	}
}
