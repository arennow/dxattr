import ArgumentParser
@testable import dxattr
import Foundation
import libdxattr
import Testing

struct FixupCommandTests {
	@Test
	func arguments() throws {
		#expect(throws: (any Error).self) { try DXAttrCommand.Fixup.parse([]) }
		#expect(throws: (any Error).self) { try DXAttrCommand.Fixup.parse(["/tree", "--input", "saved"]) }
		let command = try DXAttrCommand.Fixup.parse(["--input", "-", "--fix"])
		#expect(command.fix)
		#expect(command.input == "-")
		#expect(try !DXAttrCommand.Fixup.parse(["/tree"]).fix)
	}

	@Test
	func jsonLines() throws {
		let entry = try SidecarRename(nodePath: "/new\n😀", sidecarPath: "/._old.dxattrs", matchupID: UUID())
		var data = try JSONEncoder().encode(entry)
		data.append(contentsOf: "\r\n\n".utf8)
		#expect(try DXAttrCommand.Fixup.decodeEntries(data) == [entry])
		data.append(contentsOf: Data("bad".utf8))
		#expect(throws: (any Error).self) { try DXAttrCommand.Fixup.decodeEntries(data) }
	}

	@Test
	func rejectsInvalidPathsWhileDecoding() throws {
		let entry = try SidecarRename(nodePath: "/new", sidecarPath: "/._old.dxattrs", matchupID: UUID())
		for (node, sidecar) in [
			("relative", "/._old.dxattrs"),
			("/../new", "/._old.dxattrs"),
			("/new\0extra", "/._old.dxattrs"),
			("/new", "._old.dxattrs"),
			("/new", "/._old.dxattrs\0extra"),
			("/new", "/elsewhere/._old.dxattrs"),
			("/new", "/old.dxattrs"),
			("/new", "/._new.dxattrs"),
			("/._new.dxattrs", "/._old.dxattrs"),
		] {
			var data = try JSONEncoder().encode(entry)
			data.append(UInt8(ascii: "\n"))
			data.append(try JSONSerialization.data(withJSONObject: ["nodePath": node, "sidecarPath": sidecar, "matchupID": entry.matchupID.uuidString]))
			#expect(throws: ValidationError.self) { try DXAttrCommand.Fixup.decodeEntries(data) }
		}
	}
}
