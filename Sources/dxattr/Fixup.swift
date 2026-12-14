import ArgumentParser
import Dirs
import Foundation
import libdxattr
import SystemPackage

extension DXAttrCommand {
	struct Fixup: ParsableCommand {
		static let configuration = CommandConfiguration(abstract: "Find and optionally repair renamed files' and directories' sidecars.", discussion: "Matches UUIDs within each directory. Outputs JSON Lines; save the output and replay it with --input. Diagnostics go to stderr. Symlinks and aliases are skipped.")

		@Flag(help: "Rename verified sidecars. By default, only list pending repairs.")
		var fix = false

		@Option(help: "Read saved JSON Lines instead of scanning; use - for stdin.")
		var input: String?

		@Argument(help: "Directory roots to scan recursively (exclusive with --input).")
		var roots: [String] = []

		func validate() throws {
			guard (self.input != nil) != !self.roots.isEmpty else {
				throw ValidationError("Provide directory roots or --input, exclusively.")
			}
		}

		static func decodeEntries(_ data: Data) throws -> [SidecarRename] {
			let decoder = JSONDecoder()
			return try data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).enumerated().compactMap { index, line in
				guard !line.allSatisfy({ $0 == UInt8(ascii: "\r") || $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }) else { return nil }
				do { return try decoder.decode(SidecarRename.self, from: Data(line)) }
				catch { throw ValidationError("Invalid repair record on line \(index + 1): \(error)") }
			}
		}

		private struct Candidates {
			let entries: [SidecarRename]
			var diagnostics: [SidecarFixup.Diagnostic] = []
			var rootFailed = false
		}

		func run() throws {
			let service = SidecarFixup()
			let candidates: Candidates
			if let input {
				candidates = try self.readCandidates(from: input)
			} else {
				candidates = self.scanCandidates(using: service)
			}
			let result = self.fix ? service.apply(entries: candidates.entries) : service.verify(entries: candidates.entries)
			try self.output(result, earlier: candidates.diagnostics, rootFailed: candidates.rootFailed)
		}

		private func readCandidates(from input: String) throws -> Candidates {
			let data = try input == "-" ? FileHandle.standardInput.readDataToEndOfFile() : Data(contentsOf: URL(fileURLWithPath: input))
			return Candidates(entries: try Self.decodeEntries(data))
		}

		private func scanCandidates(using service: SidecarFixup) -> Candidates {
			var directories: [Dir] = []
			var invalidRoots: [String] = []
			let fs = RealFSInterface()
			for root in self.roots {
				do {
					let absolute = URL(fileURLWithPath: root).standardizedFileURL.path
					directories.append(try fs.dir(at: FilePath(absolute)))
				} catch { invalidRoots.append("\(root): \(error)") }
			}
			for error in invalidRoots { FileHandle.standardError.write(Data((error + "\n").utf8)) }
			let scan = service.scan(roots: directories)
			return Candidates(entries: scan.entries, diagnostics: scan.diagnostics, rootFailed: !invalidRoots.isEmpty)
		}

		private func output(_ result: SidecarFixup.Result, earlier: [SidecarFixup.Diagnostic], rootFailed: Bool) throws {
			let encoder = JSONEncoder()
			encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
			for entry in result.entries {
				var line = try encoder.encode(entry)
				line.append(UInt8(ascii: "\n"))
				try FileHandle.standardOutput.write(contentsOf: line)
			}
			let diagnostics = earlier + result.diagnostics
			for diagnostic in diagnostics {
				FileHandle.standardError.write(Data("\(diagnostic.path): \(diagnostic.message)\n".utf8))
			}
			if rootFailed || diagnostics.contains(where: \.isFailure) { throw ExitCode.failure }
		}
	}
}
