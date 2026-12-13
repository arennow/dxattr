import Dirs
@testable import libdxattr
import Testing

struct ReadonlyTests {
	let fs: MockFSInterface
	let file: File

	init() throws {
		self.fs = MockFSInterface()
		self.file = try self.fs.createFile(at: "/file")
	}

	@Test
	func noMutationsWhenReadingWithoutSidecar() throws {
		try self.fs.setWritableForTesting(at: self.fs.rootDir, writable: false)
		var fn = FocusNode(node: self.file)

		try #expect(fn.dxattrNames() == [])
		try #expect(fn.dxattrMetadata() == [])
		try #expect(fn.dxattrs() == [])
	}

	@Test
	func noMutationsWhenReadingWithSidecar() throws {
		var fn = FocusNode(node: self.file)
		try fn.setDXAttr(name: "name", value: "value!")
		_ = consume fn

		try self.fs.setWritableForTesting(at: self.fs.rootDir, writable: false)
		fn = FocusNode(node: self.file)

		try #expect(fn.dxattrNames() == ["name"])
		try #expect(fn.dxattrMetadata() == [DXAttrMetadata(name: "name", valueLength: 6)])
		try #expect(fn.dxattrs() == ["name:value!"])
	}

	// We can't mark the file as readonly because we add an xattr
	// A better solution to this would be to have MockFS keep a log of changes
	@Test
	func noMutationsOnFocusNodeContent() throws {
		try self.file.replaceContents("original")

		var fn = FocusNode(node: self.file)
		try fn.setDXAttr(name: "name", value: "value!")

		try #expect(fn.dxattrNames() == ["name"])
		try #expect(fn.dxattrMetadata() == [DXAttrMetadata(name: "name", valueLength: 6)])
		try #expect(fn.dxattrs() == ["name:value!"])
		try #expect(self.file.stringContents() == "original")
		try #expect(self.file.extendedAttributeNames().subtracting([FocusNode.matchupIDXAttrNames.preferred]) == [])
	}

	@Test
	func reportPermissionDeniedWhenMutatingReadonly() throws {
		try self.fs.setWritableForTesting(at: self.fs.rootDir, writable: false)

		var fn = FocusNode(node: self.file)
		#expect(throws: PermissionDenied.self) {
			try fn.setDXAttr(name: "name", value: "value")
		}
	}
}
