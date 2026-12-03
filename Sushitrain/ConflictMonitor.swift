// Copyright (C) 2026 Synctrain contributors
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this file,
// You can obtain one at https://mozilla.org/MPL/2.0/.
import Foundation
@preconcurrency import SushitrainCore
import UserNotifications

enum StardewDeviceResolver {
	static let defaultsKey = "stardewCustomDeviceLabels"

	static func customLabels() -> [String: String] {
		guard let json = UserDefaults.standard.string(forKey: defaultsKey), let data = json.data(using: .utf8) else {
			return [:]
		}
		return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
	}

	static func save(_ name: String, for shortID: String) {
		var labels = customLabels()
		let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
		labels[shortID] = name.isEmpty ? nil : name
		if let data = try? JSONEncoder().encode(labels), let json = String(data: data, encoding: .utf8) {
			UserDefaults.standard.set(json, forKey: defaultsKey)
		}
	}

	static func configuredLabels(_ value: String) -> [String: String] {
		var labels: [String: String] = [:]
		for pair in value.components(separatedBy: CharacterSet(charactersIn: ",;")) where !pair.contains("$(") {
			let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
			if parts.count == 2, parts[0].range(of: "^[A-Z0-9]{7}$", options: .regularExpression) != nil, !parts[1].isEmpty {
				labels[parts[0]] = parts[1]
			}
		}
		return labels
	}

	static func name(for shortID: String, client: SushitrainClient) -> String {
		guard !shortID.isEmpty else { return String(localized: "Unknown") }
		if shortID == client.shortDeviceID() { return String(localized: "This device") }
		if let name = customLabels()[shortID], !name.isEmpty { return name }
		if let peer = client.peer(withShortID: shortID), !peer.displayName.isEmpty, peer.displayName != peer.deviceID() {
			return peer.displayName
		}
		let configured = Bundle.main.object(forInfoDictionaryKey: "StardewDeviceLabels") as? String ?? ""
		return configuredLabels(configured)[shortID] ?? shortID
	}
}

enum ConflictMonitor {
	static func isConflict(_ path: String) -> Bool {
		!path.split(separator: "/").contains(".stversions")
			&& (path as NSString).lastPathComponent.contains(".sync-conflict-")
	}

	static func sourceDevice(_ path: String) -> String? {
		guard
			let range = path.range(of: #"\.sync-conflict-[0-9]{8}-[0-9]{6}-([A-Z0-9]{7})(?=\.|$)"#, options: .regularExpression)
		else { return nil }
		return String(path[range].suffix(7))
	}

	// Read only. Never follow symlinks or enter version history, even for unindexed files.
	static func paths(in folder: SushitrainFolder) -> [String]? {
		let indexed = try? folder.list("", directories: false, recurse: true).asArray()
		var paths = Set(
			(indexed ?? []).filter { path in
				isConflict(path) && (try? folder.getFileInformation(path))?.isDeleted() == false
			})
		var localReadable = false
		if let root = folder.localNativeURL,
			let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
		{
			localReadable = true
			for child in children where child.lastPathComponent != ".stversions" {
				guard let attrs = try? FileManager.default.attributesOfItem(atPath: child.path),
					let type = attrs[.type] as? FileAttributeType
				else { continue }
				if type == .typeRegular, isConflict(child.lastPathComponent) { paths.insert(child.lastPathComponent) }
				if type == .typeDirectory,
					let files = try? FileManager.default.contentsOfDirectory(at: child, includingPropertiesForKeys: nil)
				{
					for file in files {
						let path = child.lastPathComponent + "/" + file.lastPathComponent
						if isConflict(path), let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
							attrs[.type] as? FileAttributeType == .typeRegular
						{
							paths.insert(path)
						}
					}
				}
			}
		}
		return indexed != nil || localReadable ? paths.sorted() : nil
	}

	@MainActor static func notify(conflicts: [String: [String]], client: SushitrainClient) async {
		let key = "notifiedSyncConflictKeys"
		let current = Set(conflicts.flatMap { folder, paths in paths.map { folder + ":" + $0 } })
		var notified = Set(UserDefaults.standard.stringArray(forKey: key) ?? []).intersection(current)
		UserDefaults.standard.set(notified.sorted(), forKey: key)
		guard !current.subtracting(notified).isEmpty else { return }
		let center = UNUserNotificationCenter.current()
		var settings = await center.notificationSettings()
		if settings.authorizationStatus == .notDetermined {
			_ = try? await center.requestAuthorization(options: [.alert, .sound, .badge, .provisional])
			settings = await center.notificationSettings()
		}
		guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
		for folderID in conflicts.keys.sorted() {
			guard let folder = client.folder(withID: folderID) else { continue }
			let paths = conflicts[folderID, default: []].filter { !notified.contains(folderID + ":" + $0) }
			guard !paths.isEmpty else { continue }
			let details = paths.map { path in
				let device = sourceDevice(path) ?? (try? folder.getFileInformation(path))?.modifiedByShortDeviceID() ?? ""
				return "\(path) (\(StardewDeviceResolver.name(for: device, client: client)))"
			}.joined(separator: ", ")
			let content = UNMutableNotificationContent()
			content.title = String(localized: "Sync conflict detected")
			content.body = String(
				localized:
					"\(folder.displayName): \(details). Do not start the game yet. Open Synctrain and compare both saves before taking action."
			)
			content.sound = .default
			content.interruptionLevel = .active
			do {
				try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
				notified.formUnion(paths.map { folderID + ":" + $0 })
				UserDefaults.standard.set(notified.sorted(), forKey: key)
			}
			catch { Log.warn("Could not deliver conflict notification: \(error.localizedDescription)") }
		}
	}
}
