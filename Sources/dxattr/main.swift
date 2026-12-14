import ArgumentParser
import Dirs
import Foundation
import libdxattr
import SystemPackage

func makeFocusNode(path: String) throws -> FocusNode {
	var fp: FilePath = path.into()
	if fp.isRelative {
		fp.components.insert("./", at: fp.components.startIndex)
	}

	let node = try RealFSInterface().node(at: fp)
	return FocusNode(node: node)
}

struct DXAttrCommand: ParsableCommand {
	static let configuration = CommandConfiguration(commandName: "dxattr",
													abstract: "Read and write dxattrs on files and directories.",
													subcommands: [List.self, Print.self, Write.self, Delete.self, Clear.self, Fixup.self],
													defaultSubcommand: List.self)
}

// MARK: - Subcommands

extension DXAttrCommand {
	struct List: ParsableCommand {
		static let configuration = CommandConfiguration(abstract: "List dxattr names on a file (default).")

		@Flag(name: [.customShort("i"), .long], help: "Ignore mismatches between focus node and sidecar file.")
		var ignoreMismatches = false

		@Flag(name: .customShort("v"), help: "Also show each attribute's value.")
		var verbose = false

		@Argument(help: "The file or directory to inspect.")
		var files: [String]

		func run() throws {
			let multipleFiles = self.files.count > 1
			for file in self.files {
				var fn = try makeFocusNode(path: file)
				fn.ignoreMismatches = self.ignoreMismatches

				if self.verbose {
					let attrs = try fn.dxattrs()

					guard !attrs.isEmpty else { continue }
					if multipleFiles {
						print("\(file):")
					}

					for attr in attrs {
						let line = "\(attr.name): \(String(decoding: attr.value, as: UTF8.self))"
						print(multipleFiles ? "  \(line)" : line)
					}
				} else {
					let metadatas = try fn.dxattrMetadata()

					guard !metadatas.isEmpty else { continue }
					if multipleFiles {
						print("\(file):")
					}

					for metadata in metadatas {
						let line = "\(metadata.name): \(metadata.valueLength.usFormatted) bytes"
						print(multipleFiles ? "  \(line)" : line)
					}
				}
			}
		}
	}

	struct Print: ParsableCommand {
		static let configuration = CommandConfiguration(abstract: "Print the value of a named dxattr.")

		@Flag(name: [.customShort("i"), .long], help: "Ignore mismatches between focus node and sidecar file.")
		var ignoreMismatches = false

		@Flag(name: .customShort("v"), help: "Print in 'name: value' format.")
		var verbose = false

		@Argument(help: "The file or directory to inspect.")
		var file: String

		@Argument(help: "The dxattr name to read.")
		var name: String

		func run() throws {
			var fn = try makeFocusNode(path: file)
			fn.ignoreMismatches = self.ignoreMismatches
			let attrs = try fn.dxattrs()
			guard let attr = attrs.first(where: { $0.name == name }) else {
				throw ValidationError("No such dxattr: \(self.name)")
			}
			let value = String(decoding: attr.value, as: UTF8.self)
			if self.verbose {
				print("\(self.name): \(value)")
			} else {
				print(value)
			}
		}
	}

	struct Write: ParsableCommand {
		static let configuration = CommandConfiguration(abstract: "Write (upsert) a dxattr on a file.")

		@Flag(name: [.customShort("i"), .long], help: "Ignore mismatches between focus node and sidecar file.")
		var ignoreMismatches = false

		@Flag(name: [.customShort("s"), .long], help: "Read value from stdin.")
		var stdin: Bool = false

		@Argument(help: "The file or directory to modify.")
		var file: String

		@Argument(help: "The dxattr name to write.")
		var name: String

		@Argument(help: "The value to store. Omit when reading from stdin (-s).")
		var value: String?

		func validate() throws {
			if self.stdin, self.value != nil {
				throw ValidationError("Provide either a value argument or --stdin, not both.")
			}
			if !self.stdin, self.value == nil {
				throw ValidationError("Provide a value argument or --stdin to read from stdin.")
			}
		}

		func run() throws {
			var fn = try makeFocusNode(path: file)
			fn.ignoreMismatches = self.ignoreMismatches
			if let value {
				try fn.setDXAttr(name: self.name, value: value)
			} else {
				let data = FileHandle.standardInput.readDataToEndOfFile()
				try fn.setDXAttr(name: self.name, value: data)
			}
		}
	}

	struct Delete: ParsableCommand {
		static let configuration = CommandConfiguration(abstract: "Delete a named dxattr from a file.")

		@Flag(name: [.customShort("i"), .long], help: "Ignore mismatches between focus node and sidecar file.")
		var ignoreMismatches = false

		@Argument(help: "The file or directory to modify.")
		var file: String

		@Argument(help: "The dxattr name to delete.")
		var name: String

		func run() throws {
			var fn = try makeFocusNode(path: file)
			fn.ignoreMismatches = self.ignoreMismatches
			try fn.removeDXAttr(name: self.name)
		}
	}

	struct Clear: ParsableCommand {
		static let configuration = CommandConfiguration(abstract: "Remove all dxattrs from a file.")

		@Flag(name: [.customShort("i"), .long], help: "Ignore mismatches between focus node and sidecar file.")
		var ignoreMismatches = false

		@Argument(help: "The file or directory to clear.")
		var file: String

		func run() throws {
			var fn = try makeFocusNode(path: file)
			fn.ignoreMismatches = self.ignoreMismatches
			try fn.clearDXAttrs()
		}
	}
}

DXAttrCommand.main()
