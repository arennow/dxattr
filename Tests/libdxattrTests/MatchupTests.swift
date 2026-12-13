import Dirs
import Foundation
@testable import libdxattr
import Testing

struct MatchupTests {
	let fs: MockFSInterface
	let file: File
	var existingSidecarFile: File? {
		try? self.fs.rootDir.file(at: "/._file.dxattrs")
	}

	init() throws {
		self.fs = MockFSInterface()
		self.file = try self.fs.createFile(at: "/file")
	}

	@discardableResult
	func withFN<R>(_ body: (inout FocusNode) throws -> R) rethrows -> R {
		var fn = FocusNode(node: self.file)
		return try body(&fn)
	}

	@Test
	func noSidecarNoMatchups() throws {
		try #expect(self.file.extendedAttributeNames() == [])

		try self.withFN { fn in
			try fn.setDXAttr(name: "name", value: "value")
			try fn.clearDXAttrs()
		}

		try self.withFN { fn in
			try #expect(fn.fnMatchupsIfAny() == nil)
			try #expect(fn.dbMatchupsIfAny() == nil)
		}

		try #expect(self.file.extendedAttributeNames() == [])
	}

	@Test
	func yesSidecarYesMatchups() throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "name", value: "value")
		}

		let (fnMatchups, dbMatchups) = try self.withFN { fn in
			try (fn.fnMatchupsIfAny(), fn.dbMatchupsIfAny())
		}

		#expect(fnMatchups == dbMatchups)

		try #expect(self.file.extendedAttributeNames() == [FocusNode.matchupIDXAttrNames.preferred])
		let uuid = try #require(fnMatchups?.matchupID)
		#if os(Linux)
			try #expect(self.file.extendedAttributeString(named: FocusNode.smbMatchupIDXAttrName) == uuid.uuidString + "\0")
		#else
			try #expect(self.file.extendedAttributeString(named: FocusNode.matchupIDXAttrName) == uuid.uuidString)
		#endif
	}

	@Test
	func nonMatchingMatchups() throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "name", value: "value")
		}

		try self.file.setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: UUID().uuidString)
		self.withFN { fn in
			#expect(throws: Matchups.Mismatch(source: .both, kind: .valueMismatch, facet: .matchupID)) {
				try fn.dxattrs()
			}
		}

		try self.file.removeExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred)
		self.withFN { fn in
			#expect(throws: Matchups.Mismatch(source: .focusNode, kind: .missing, facet: .matchupID)) {
				try fn.dxattrs()
			}
		}
	}

	@Test
	func fnMatchupIDButNoDB() throws {
		try self.file.setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: "any random string")
		self.withFN { fn in
			#expect(throws: Matchups.MissingSidecar()) {
				try fn.dxattrs()
			}
		}
	}

	@Test
	func overrideNonMatchingMatchupsForReads() throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "name", value: "value")
		}

		try self.file.setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: UUID().uuidString)
		try self.withFN { fn in
			#expect(throws: Matchups.Mismatch(source: .both, kind: .valueMismatch, facet: .matchupID)) {
				try fn.dxattrs()
			}

			fn.ignoreMismatches = true
			try #expect(fn.dxattrNames() == ["name"])
			try #expect(fn.dxattrMetadata() == [.init(name: "name", valueLength: 5)])
			try #expect(fn.dxattrs() == ["name:value"])
		}

		try self.existingSidecarFile?.delete()
		try self.withFN { fn in
			#expect(throws: Matchups.MissingSidecar()) {
				try fn.dxattrs()
			}

			fn.ignoreMismatches = true
			try #expect(fn.dxattrNames() == [])
			try #expect(fn.dxattrMetadata() == [])
			try #expect(fn.dxattrs() == [])
		}
	}

	@Test
	func overrideNonMatchingMatchupsForWrites() throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "name1", value: "value1")
		}

		let newUUID = UUID()

		try self.file.setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: newUUID.uuidString)
		try self.withFN { fn in
			#expect(throws: Matchups.Mismatch(source: .both, kind: .valueMismatch, facet: .matchupID)) {
				try fn.setDXAttr(name: "name2", value: "value2")
			}

			fn.ignoreMismatches = true
			try fn.setDXAttr(name: "name3", value: "value3")
			try #expect(fn.dxattrs() == ["name1:value1", "name3:value3"])
			try #expect(fn.dbMatchupsIfAny()?.matchupID == newUUID)
		}

		try self.existingSidecarFile?.delete()
		try self.withFN { fn in
			#expect(throws: Matchups.MissingSidecar()) {
				try fn.setDXAttr(name: "name4", value: "value4")
			}

			fn.ignoreMismatches = true
			try fn.setDXAttr(name: "name5", value: "value5")

			try #expect(fn.dxattrs() == ["name5:value5"])
			try #expect(fn.dbMatchupsIfAny()?.matchupID == newUUID)
		}
	}

	@Test
	func overrideNonMatchingMatchupsForRemoves() throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "name1", value: "value1")
			try fn.setDXAttr(name: "name2", value: "value2")
		}

		let newUUID = UUID()

		try self.file.setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: newUUID.uuidString)
		try self.withFN { fn in
			#expect(throws: Matchups.Mismatch(source: .both, kind: .valueMismatch, facet: .matchupID)) {
				try fn.removeDXAttr(name: "name1")
			}

			fn.ignoreMismatches = true
			try fn.removeDXAttr(name: "name1")
			try #expect(fn.dxattrs() == ["name2:value2"])
			try #expect(fn.fnMatchupsIfAny()?.matchupID == newUUID)
			try #expect(fn.dbMatchupsIfAny()?.matchupID == newUUID)
		}

		try self.existingSidecarFile?.delete()
		try self.withFN { fn in
			#expect(throws: Matchups.MissingSidecar()) {
				try fn.removeDXAttr(name: "name2")
			}

			fn.ignoreMismatches = true
			try fn.removeDXAttr(name: "name2")

			try #expect(fn.dxattrs() == [])
		}

		try self.withFN { fn in
			try #expect(fn.fnMatchupsIfAny()?.matchupID == nil)
		}
		#expect(self.existingSidecarFile == nil)
	}

	@Test(arguments: [FocusNode.matchupIDXAttrName, FocusNode.smbMatchupIDXAttrName])
	func matchupXAttrNameRead(_ name: String) throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "key", value: "val")
		}

		let originalUUID = try #require(self.withFN { fn in try fn.fnMatchupsIfAny()?.matchupID })
		try self.file.removeExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred)
		try self.file.setExtendedAttribute(named: name, to: originalUUID.uuidString)

		try self.withFN { fn in
			try #expect(fn.fnMatchupsIfAny()?.matchupID == originalUUID)
			try #expect(fn.dxattrs() == ["key:val"])
		}
	}

	@Test(arguments: [FocusNode.matchupIDXAttrName, FocusNode.smbMatchupIDXAttrName])
	func matchupXAttrNameWritePreservesExistingID(_ name: String) throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "key", value: "val")
		}

		let originalUUID = try #require(self.withFN { fn in try fn.fnMatchupsIfAny()?.matchupID })
		try self.file.removeExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred)
		try self.file.setExtendedAttribute(named: name, to: originalUUID.uuidString)

		try self.withFN { fn in
			try fn.setDXAttr(name: "key2", value: "val2")
			try #expect(fn.fnMatchupsIfAny()?.matchupID == originalUUID)
			try #expect(fn.dbMatchupsIfAny()?.matchupID == originalUUID)
			try #expect(fn.dxattrs() == ["key:val", "key2:val2"])
		}

		try #expect(self.file.extendedAttributeNames() == [name])
		try #expect(self.file.extendedAttributeString(named: name) == originalUUID.uuidString)
	}

	@Test(arguments: [false, true])
	func smbMatchupIDStorageEncoding(hasMarker: Bool) throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "key", value: "val")
		}

		let originalUUID = try #require(self.withFN { fn in try fn.fnMatchupsIfAny()?.matchupID })
		try self.file.removeExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred)
		let storedValue = originalUUID.uuidString + (hasMarker ? "\0" : "")
		try self.file.setExtendedAttribute(named: FocusNode.smbMatchupIDXAttrName, to: storedValue)

		// Reads accept both storage formats without modifying the file.
		try self.withFN { fn in
			try #expect(fn.fnMatchupsIfAny()?.matchupID == originalUUID)
			try #expect(fn.dxattrs() == ["key:val"])
		}
		try #expect(self.file.extendedAttributeString(named: FocusNode.smbMatchupIDXAttrName) == storedValue)

		try self.withFN { fn in
			try fn.setDXAttr(name: "key2", value: "val2")
		}
		try #expect(self.file.extendedAttributeNames() == [FocusNode.smbMatchupIDXAttrName])
		try #expect(self.file.extendedAttribute(named: FocusNode.smbMatchupIDXAttrName) == Data(storedValue.utf8))
		try self.withFN { fn in
			try #expect(fn.fnMatchupsIfAny()?.matchupID == originalUUID)
			try #expect(fn.dbMatchupsIfAny()?.matchupID == originalUUID)
			try #expect(fn.dxattrs() == ["key:val", "key2:val2"])
			try fn.clearDXAttrs()
		}
		try #expect(self.file.extendedAttributeNames() == [])
		#expect(self.existingSidecarFile == nil)
	}

	@Test
	func preferredMatchupXAttrNameTakesPrecedence() throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "key", value: "val")
		}

		let originalUUID = try #require(self.withFN { fn in try fn.fnMatchupsIfAny()?.matchupID })
		for name in [FocusNode.matchupIDXAttrName, FocusNode.smbMatchupIDXAttrName] {
			try self.file.setExtendedAttribute(named: name, to: UUID().uuidString)
		}
		try self.file.setExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred, to: originalUUID.uuidString)

		try self.withFN { fn in
			try #expect(fn.fnMatchupsIfAny()?.matchupID == originalUUID)
			try fn.setDXAttr(name: "key2", value: "val2")
			try #expect(fn.dbMatchupsIfAny()?.matchupID == originalUUID)
			try #expect(fn.dxattrs() == ["key:val", "key2:val2"])
		}
	}

	@Test(arguments: [
		[FocusNode.matchupIDXAttrName],
		[FocusNode.smbMatchupIDXAttrName],
		[FocusNode.matchupIDXAttrName, FocusNode.smbMatchupIDXAttrName],
	], [false, true])
	func matchupXAttrCleanup(_ names: [String], missingSidecar: Bool) throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "key", value: "val")
		}

		let originalUUID = try #require(self.withFN { fn in try fn.fnMatchupsIfAny()?.matchupID })
		try self.file.removeExtendedAttribute(named: FocusNode.matchupIDXAttrNames.preferred)
		for name in names {
			try self.file.setExtendedAttribute(named: name, to: originalUUID.uuidString)
		}

		if missingSidecar {
			try #require(self.existingSidecarFile).delete()
			self.withFN { fn in
				#expect(throws: Matchups.MissingSidecar()) {
					try fn.dxattrs()
				}
			}
		} else {
			try self.withFN { fn in
				try fn.clearDXAttrs()
			}
		}

		try #expect(self.file.extendedAttributeNames() == [])
		#expect(self.existingSidecarFile == nil)
	}

	@Test
	func newMatchupIDUsesPlatformNameOnly() throws {
		try self.withFN { fn in
			try fn.setDXAttr(name: "key", value: "val")
		}

		let uuid = try #require(self.withFN { fn in try fn.fnMatchupsIfAny()?.matchupID })
		#if os(Linux)
			try #expect(self.file.extendedAttributeNames() == [FocusNode.smbMatchupIDXAttrName])
			try #expect(self.file.extendedAttribute(named: FocusNode.smbMatchupIDXAttrName) == Data((uuid.uuidString + "\0").utf8))
		#else
			try #expect(self.file.extendedAttributeNames() == [FocusNode.matchupIDXAttrName])
			try #expect(self.file.extendedAttribute(named: FocusNode.matchupIDXAttrName) == Data(uuid.uuidString.utf8))
		#endif
	}
}
