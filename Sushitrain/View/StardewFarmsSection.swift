// Copyright (C) 2026 Synctrain contributors
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.
import Foundation
import SwiftUI
@preconcurrency import SushitrainCore

struct StardewFarm: Identifiable, Sendable {
	let id: String
	let farmName: String
	let playerName: String
	let year: Int?
	let season: Int?
	let day: Int?
	let gameVersion: String
	let millisecondsPlayed: Int64?
	let modified: Date?
	let hasEmergencySave: Bool
}

// Compare numeric components, ignoring platform-specific fourth components.
private struct StardewCoreVersion: Hashable, Comparable, Sendable {
	let components: [Int]

	init?(_ value: String) {
		let parts = value.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).prefix(3)
		guard !parts.isEmpty else { return nil }
		let numbers = parts.compactMap { Int($0) }
		guard numbers.count == parts.count else { return nil }
		components = numbers + Array(repeating: 0, count: 3 - numbers.count)
	}

	var description: String { components.map(String.init).joined(separator: ".") }

	static func < (lhs: Self, rhs: Self) -> Bool {
		lhs.components.lexicographicallyPrecedes(rhs.components)
	}
}

// Share requests across folder views; failures leave the last successful cache intact.
private actor StardewAppStoreVersion {
	static let shared = StardewAppStoreVersion()
	private var request: Task<String?, Never>?

	private struct Lookup: Decodable {
		let results: [App]
		struct App: Decodable {
			let trackId: Int?
			let bundleId: String?
			let version: String?
		}
	}

	static func needsRefresh(cached: String, checkedAt: Double, versions: [StardewCoreVersion], now: Double) -> Bool {
		guard let cachedVersion = StardewCoreVersion(cached), checkedAt > 0 else { return true }
		let elapsed = now - checkedAt
		return elapsed >= 86_400 || (elapsed > 300 && versions.contains { $0 > cachedVersion })
	}

	func refresh(versions: [StardewCoreVersion]) async {
		if let request {
			_ = await request.value
			return
		}
		let defaults = UserDefaults.standard
		guard
			Self.needsRefresh(
				cached: defaults.string(forKey: "stardewAppStoreCoreVersion") ?? "",
				checkedAt: defaults.double(forKey: "stardewAppStoreCheckedAt"), versions: versions,
				now: Date().timeIntervalSince1970)
		else { return }
		let task = Task<String?, Never> {
			do {
				let url = URL(string: "https://itunes.apple.com/lookup?id=1406710800")!
				var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
				request.httpMethod = "GET"
				let (data, response) = try await URLSession.shared.data(for: request)
				guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
					return nil
				}
				let lookup = try JSONDecoder().decode(Lookup.self, from: data)
				return lookup.results.lazy.filter {
					$0.trackId == 1_406_710_800 || $0.bundleId == "com.chucklefish.stardewvalley"
				}.compactMap { $0.version.flatMap(StardewCoreVersion.init)?.description }.first
			}
			catch { return nil }
		}
		request = task
		if let version = await task.value {
			defaults.set(version, forKey: "stardewAppStoreCoreVersion")
			defaults.set(Date().timeIntervalSince1970, forKey: "stardewAppStoreCheckedAt")
		}
		request = nil
	}
}

// A separate parser per file keeps all delegate state on the background task.
private final class StardewFarmerParser: NSObject, XMLParserDelegate {
	private var depth = 0
	private var isFarmer = false
	private var text = ""
	private var fields: [String: String] = [:]
	private static let fieldNames: Set<String> = [
		"farmName", "name", "yearForSaveGame", "year", "seasonForSaveGame", "currentSeason",
		"dayOfMonthForSaveGame", "dayOfMonth", "gameVersion", "millisecondsPlayed",
	]

	func parse(_ data: Data) -> [String: String]? {
		let parser = XMLParser(data: data)
		parser.shouldResolveExternalEntities = false
		parser.delegate = self
		guard parser.parse(), isFarmer, let name = fields["farmName"], !name.isEmpty else { return nil }
		return fields
	}

	func parser(
		_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
		attributes attributeDict: [String: String]
	) {
		depth += 1
		if depth == 1 {
			isFarmer = elementName == "Farmer"
			if !isFarmer { parser.abortParsing() }
		}
		if depth == 2 { text = "" }
	}

	func parser(_ parser: XMLParser, foundCharacters string: String) {
		if depth == 2 { text += string }
	}

	func parser(_ parser: XMLParser, foundCDATA cdataBlock: Data) {
		if depth == 2, let string = String(data: cdataBlock, encoding: .utf8) { text += string }
	}

	func parser(
		_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
	) {
		if depth == 2, Self.fieldNames.contains(elementName) {
			fields[elementName] = text.trimmingCharacters(in: .whitespacesAndNewlines)
		}
		depth -= 1
	}

	func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
		parser.abortParsing()
	}

	func parser(
		_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?
	) {
		parser.abortParsing()
	}
}

private enum StardewFarmReader {
	static func season(_ value: String?) -> Int? {
		switch value?.lowercased() {
		case "0", "spring": return 0
		case "1", "summer": return 1
		case "2", "fall": return 2
		case "3", "winter": return 3
		default: return nil
		}
	}

	static func read(folder: SushitrainFolder) -> [StardewFarm] {
		let root = folder.localNativeURL ?? (folder.path().isEmpty ? nil : URL(fileURLWithPath: folder.path()))
		guard folder.exists(), folder.isRegularFolder, let root else { return [] }
		let manager = FileManager.default
		var directories = Set((try? folder.list("", directories: true, recurse: false).asArray()) ?? [])
		if directories.isEmpty || folder.isPaused() {
			directories.formUnion((try? manager.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? [])
		}
		let rootEmergency = manager.fileExists(
			atPath: root.appendingPathComponent("EMERGENCY_SAVE").path(percentEncoded: false))
		let limit = 2 * 1_024 * 1_024
		return directories.sorted().compactMap { directory in
			guard !Task.isCancelled, !directory.hasPrefix("."), !directory.contains("/"), directory != ".." else {
				return nil
			}
			let farmURL = root.appendingPathComponent(directory, isDirectory: true)
			let infoURL = farmURL.appendingPathComponent("SaveGameInfo")
			// Do not follow symlinks outside the selected folder or to another save file.
			guard let farmAttributes = try? manager.attributesOfItem(atPath: farmURL.path(percentEncoded: false)),
				farmAttributes[.type] as? FileAttributeType == .typeDirectory,
				let infoAttributes = try? manager.attributesOfItem(atPath: infoURL.path(percentEncoded: false)),
				infoAttributes[.type] as? FileAttributeType == .typeRegular,
				let size = infoAttributes[.size] as? NSNumber, size.int64Value <= Int64(limit)
			else { return nil }
			guard let data = try? Data(contentsOf: infoURL), data.count <= limit,
				let fields = StardewFarmerParser().parse(data)
			else {
				Log.warn("Could not read or parse Stardew Valley SaveGameInfo in \(directory)")
				return nil
			}
			let emergency =
				rootEmergency
				|| (try? manager.contentsOfDirectory(atPath: farmURL.path(percentEncoded: false)))?
					.contains(where: { $0.hasSuffix("_SVEMERG") }) == true
			return StardewFarm(
				id: directory, farmName: fields["farmName"] ?? directory, playerName: fields["name"] ?? "",
				year: fields["yearForSaveGame"].flatMap(Int.init) ?? fields["year"].flatMap(Int.init),
				season: season(fields["seasonForSaveGame"]) ?? season(fields["currentSeason"]),
				day: fields["dayOfMonthForSaveGame"].flatMap(Int.init) ?? fields["dayOfMonth"].flatMap(Int.init),
				gameVersion: fields["gameVersion"] ?? "",
				millisecondsPlayed: fields["millisecondsPlayed"].flatMap(Int64.init),
				modified: infoAttributes[.modificationDate] as? Date, hasEmergencySave: emergency)
		}
	}
}

// Attach this to the parent List/Form so scanning starts even before any farm rows exist.
private struct StardewFarmsLoader: ViewModifier {
	@Environment(AppState.self) private var appState
	@AppStorage("stardewAcknowledgedSaveVersion") private var acknowledgedSaveVersion = ""
	let folder: SushitrainFolder
	let isEnabled: Bool
	let directoryCount: Int
	@Binding var farms: [StardewFarm]

	private struct LoadID: Equatable {
		let folderID: String
		let eventCounter: Int
		let scanRevision: Int
		let isEnabled: Bool
		let directoryCount: Int
	}

	func body(content: Content) -> some View {
		content.task(
			id: LoadID(
				folderID: folder.folderID, eventCounter: appState.eventCounter,
				scanRevision: appState.folderScanRevisions[folder.folderID, default: 0],
				isEnabled: isEnabled, directoryCount: directoryCount)
		) {
			guard isEnabled else {
				farms = []
				return
			}
			let folder = folder
			let scanTask = Task.detached(priority: .utility) { StardewFarmReader.read(folder: folder) }
			let result = await withTaskCancellationHandler {
				await scanTask.value
			} onCancel: {
				scanTask.cancel()
			}
			guard !Task.isCancelled else { return }
			farms = result
			let versions = result.compactMap { StardewCoreVersion($0.gameVersion) }
			if acknowledgedSaveVersion.isEmpty, versions.count == result.count,
				Set(versions).count == 1, let version = versions.first
			{
				acknowledgedSaveVersion = version.description
			}
			if !result.isEmpty { await StardewAppStoreVersion.shared.refresh(versions: versions) }
		}
	}
}

extension View {
	func stardewFarmsLoader(
		folder: SushitrainFolder, isEnabled: Bool = true, directoryCount: Int = 0, farms: Binding<[StardewFarm]>
	) -> some View {
		modifier(StardewFarmsLoader(folder: folder, isEnabled: isEnabled, directoryCount: directoryCount, farms: farms))
	}
}

struct StardewFarmsSection: View {
	@AppStorage("stardewAppStoreCoreVersion") private var appStoreCoreVersion = ""
	@AppStorage("stardewAcknowledgedSaveVersion") private var acknowledgedSaveVersion = ""
	@AppStorage("stardewDismissedAppStoreVersion") private var dismissedAppStoreVersion = ""
	let farms: [StardewFarm]

	private var versions: [StardewCoreVersion] { farms.compactMap { StardewCoreVersion($0.gameVersion) } }
	private var uniqueVersions: Set<StardewCoreVersion> { Set(versions) }
	private var uniformVersion: StardewCoreVersion? {
		versions.count == farms.count && uniqueVersions.count == 1 ? versions.first : nil
	}
	private var appStoreVersion: StardewCoreVersion? { StardewCoreVersion(appStoreCoreVersion) }
	private var savesExceedAppStore: Bool {
		guard let appStoreVersion else { return false }
		return versions.contains { $0 > appStoreVersion }
	}

	private func highlightVersion(_ value: String) -> Bool {
		guard let version = StardewCoreVersion(value) else { return false }
		if let appStoreVersion, version > appStoreVersion { return true }
		guard uniqueVersions.count > 1 else { return false }
		let counts = Dictionary(grouping: versions, by: { $0 }).mapValues(\.count)
		let largestCount = counts.values.max() ?? 0
		let leaders = counts.filter { $0.value == largestCount }
		return leaders.count != 1 || counts[version] != largestCount
	}

	var body: some View {
		Section {
			if let appStoreVersion, savesExceedAppStore, let newestSave = versions.max() {
				Label {
					Text(
						"Save version \(newestSave.description) is newer than the latest iOS App Store version (\(appStoreVersion.description)). This save cannot be loaded on iOS until the mobile update is released."
					)
				} icon: {
					Image(systemName: "exclamationmark.triangle.fill")
				}.foregroundStyle(.orange)
			}
			if uniqueVersions.count > 1 {
				Label(
					"Farms in this folder use different game versions. Make sure the game is updated to the same version on every device.",
					systemImage: "exclamationmark.triangle.fill"
				).foregroundStyle(.orange)
			}
			if let version = uniformVersion, !acknowledgedSaveVersion.isEmpty,
				version != StardewCoreVersion(acknowledgedSaveVersion), !savesExceedAppStore
			{
				VStack(alignment: .leading, spacing: 6) {
					Text(
						"Save version has changed to \(version.description). Before playing, make sure this device and Steam on your computer are both updated to \(version.description)."
					)
					Button("Got it") { acknowledgedSaveVersion = version.description }
				}
			}
			if let appStoreVersion, let saveVersion = versions.max(), appStoreVersion > saveVersion,
				StardewCoreVersion(dismissedAppStoreVersion) != appStoreVersion
			{
				VStack(alignment: .leading, spacing: 6) {
					Text(
						"iOS App Store version \(appStoreVersion.description) is available (current save: \(saveVersion.description)). If this device is updated and you save on mobile, update Steam before playing on your computer again."
					)
					Button(String(localized: "Dismiss App Store version", defaultValue: "Dismiss")) {
						dismissedAppStoreVersion = appStoreVersion.description
					}
				}.foregroundStyle(.secondary)
			}
			ForEach(farms) { farm in farmRow(farm) }
			if farms.contains(where: \.hasEmergencySave) {
				Label(
					"Emergency save detected. When opening Stardew Valley on iOS, decline the option to restore interrupted progress to avoid loading an older save.",
					systemImage: "info.circle"
				).font(.footnote).foregroundStyle(.secondary)
			}
		} header: {
			Text("Stardew Valley farms")
		}
	}

	private func seasonName(_ season: Int) -> String {
		switch season {
		case 0: return String(localized: "Spring")
		case 1: return String(localized: "Summer")
		case 2: return String(localized: "Fall")
		default: return String(localized: "Winter")
		}
	}

	private func farmRow(_ farm: StardewFarm) -> some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(farm.farmName).font(.headline)
			if !farm.playerName.isEmpty { LabeledContent("Farmer", value: farm.playerName) }
			if let year = farm.year, let season = farm.season, let day = farm.day {
				Text("Year \(year) · \(seasonName(season)) \(day)")
			}
			LabeledContent("Game version") {
				Group {
					if farm.gameVersion.isEmpty {
						Text("Unknown")
					}
					else {
						Text(farm.gameVersion)
					}
				}
				.foregroundStyle(
					highlightVersion(farm.gameVersion) ? Color.orange : Color.secondary)
			}
			if let milliseconds = farm.millisecondsPlayed, milliseconds >= 0 {
				let minutes = milliseconds / 60_000
				LabeledContent("Time played") { Text("\(minutes / 60) hr \(minutes % 60) min") }
			}
			if let modified = farm.modified {
				LabeledContent("Save modified") { Text(modified, format: .dateTime.year().month().day().hour().minute()) }
			}
		}.font(.subheadline)
	}
}
