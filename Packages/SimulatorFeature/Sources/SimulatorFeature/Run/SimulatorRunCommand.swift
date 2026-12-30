import Foundation

/// What the pane's Run button types into a terminal tab: a script that builds a scheme for the
/// pane's simulator, installs the app and launches it with its console attached, as ⌘R in Xcode
/// does without the debugger. A Mac app is built for this Mac and started here instead.
///
/// The work is in a script file rather than in the typed line, so the tab shows one short command
/// the user can read and run again by hand. The app writes the file each time it runs one, so it
/// always matches the app's version.
public nonisolated enum SimulatorRunCommand {
	static let scriptName = "run-app.sh"

	/// What the script takes in place of a simulator's UDID to run the app on this Mac.
	static let macDestination = "mac"

	/// The line typed into the tab. A Mac app ignores `device`; any other needs one.
	static func command(scriptPath: String, projectPath: String, scheme: XcodeScheme, device: SimulatorDevice?) -> String {
		let destination = scheme.runsOnMac ? [macDestination, "My Mac"] : [device?.id ?? "", device?.name ?? ""]
		return (["/bin/bash", scriptPath, projectPath, scheme.name, scheme.productName ?? ""] + destination)
			.map(shellQuoted)
			.joined(separator: " ")
	}

	/// `value` single-quoted for a POSIX shell, so spaces and `$` in paths and names stay literal.
	/// A word of only safe characters is left bare to keep the line readable.
	static func shellQuoted(_ value: String) -> String {
		let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+=:,@"))
		if !value.isEmpty, value.unicodeScalars.allSatisfy({ $0.isASCII && safe.contains($0) }) {
			return value
		}
		return "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
	}

	/// Writes the script to `folder` and returns the command that runs it for `scheme` on
	/// `device`.
	static func prepare(in folder: URL, projectPath: String, scheme: XcodeScheme, device: SimulatorDevice?) throws -> String {
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let scriptURL = folder.appending(component: scriptName)
		try script.write(to: scriptURL, atomically: true, encoding: .utf8)
		return command(scriptPath: scriptURL.path(percentEncoded: false), projectPath: projectPath, scheme: scheme, device: device)
	}

	/// Where the script is kept: the app's own Application Support folder, named by bundle id so
	/// the debug build keeps its own.
	static func defaultFolder() -> URL {
		let urls = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
		let appSupport = urls.first ?? URL(fileURLWithPath: NSHomeDirectory())
			.appending(component: "Library/Application Support")
		return appSupport
			.appending(component: Bundle.main.bundleIdentifier ?? "BridgeCommander")
			.appending(component: "Scripts")
	}

	/// bash, not the user's shell: macOS's bash 3.2 is always there and behaves the same for
	/// everyone. The build settings are read after the build because a build phase may generate
	/// what they depend on. They list each target the scheme builds; the app is the one named
	/// `product`, or with no product (a scheme Xcode made up) the first `.app`. An extension's
	/// scheme launches an app it may not list, which is looked for where the products go. That is
	/// Xcode's own derived data, so a build here and one in Xcode share their work. Ctrl-C reaches `simctl launch`, which
	/// passes it to the app; the trap terminates the app anyway, in case it ignores the signal.
	/// OSC 9 posts the outcome as the tab's notification, for a build left running in another tab.
	///
	/// A Mac app's executable runs as the script's child, so what it prints shows in the tab, and
	/// `OS_ACTIVITY_DT_MODE` sends its os_log messages there too, as Xcode's console has them. A
	/// background job, it ignores Ctrl-C — which the trap turns into SIGTERM, so `wait` returns at
	/// once rather than when the app chooses to quit. A copy left running from an earlier build is
	/// terminated first, as Xcode does; it is matched by its executable's path, so another copy of
	/// the app (the installed release) is left alone. The script stops instead when that copy is the
	/// app this terminal is in (a debug build of Bridge Commander running its own project), which
	/// would take the script down with it, or when it does not quit.
	static let script = #"""
	#!/bin/bash
	# Written by Bridge Commander for the simulator pane's Run button: builds a scheme for a
	# simulator, installs the app and launches it with its console in this terminal — or, given
	# "mac" for the simulator, builds a Mac app and runs it on this Mac.
	# Usage: run-app.sh <workspace-or-project> <scheme> <product.app or ""> <simulator-udid or mac> [device-name]
	set -uo pipefail

	container=$1 scheme=$2 product=$3 udid=$4 device=${5:-$4}
	case $container in
		*.xcworkspace) container_flag=-workspace ;;
		*) container_flag=-project ;;
	esac

	notify() { printf '\033]9;%s\007' "$1"; }
	step() { printf '\n\033[1;34m▸ %s\033[0m\n' "$1"; }
	fail() { printf '\n\033[1;31m✗ %s\033[0m\n' "$1"; notify "$1"; exit 1; }

	[ -n "$udid" ] || fail "No simulator to run $scheme on"
	if [ "$udid" = mac ]; then
		destination="platform=macOS"
	else
		destination="platform=iOS Simulator,id=$udid"
	fi

	step "Building $scheme for $device"
	if command -v xcbeautify >/dev/null 2>&1; then
		xcodebuild "$container_flag" "$container" -scheme "$scheme" -destination "$destination" build | xcbeautify
	else
		printf 'Only warnings and errors are shown; install xcbeautify to follow the build.\n'
		xcodebuild -quiet "$container_flag" "$container" -scheme "$scheme" -destination "$destination" build
	fi || fail "Build of $scheme failed"

	settings=$(xcodebuild "$container_flag" "$container" -scheme "$scheme" -destination "$destination" -showBuildSettings -json 2>/dev/null) \
		|| fail "Could not read the build settings of $scheme"
	setting() { plutil -extract "$1.buildSettings.$2" raw - <<<"$settings" 2>/dev/null; }
	app=
	i=0
	while target_dir=$(setting "$i" TARGET_BUILD_DIR); do
		name=$(setting "$i" FULL_PRODUCT_NAME)
		if [ "$name" = "$product" ] || { [ -z "$product" ] && [ "${name%.app}" != "$name" ]; }; then
			app="$target_dir/$name"
			break
		fi
		i=$((i + 1))
	done
	if [ -z "$app" ] && [ -n "$product" ]; then
		app="$(setting 0 BUILT_PRODUCTS_DIR)/$product"
	fi
	[ -n "$app" ] && [ -d "$app" ] || fail "The app $scheme builds was not found${app:+ at $app}"
	product=${app##*/}

	if [ "$udid" = mac ]; then
		executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Contents/Info.plist") \
			|| fail "$product has no executable"
		executable="$app/Contents/MacOS/$executable"
		running=$(ps -axo pid=,command= | EXE="$executable" awk '{
			pid = $1; sub(/^ *[0-9]+ /, "")
			if ($0 == ENVIRON["EXE"] || index($0, ENVIRON["EXE"] " ") == 1) print pid
		}')
		if [ -n "$running" ]; then
			ancestor=$$
			while [ "${ancestor:-0}" -gt 1 ]; do
				for pid in $running; do
					[ "$pid" != "$ancestor" ] || fail "Built $product, but this terminal is in it: quit it and open it again to run the new build"
				done
				ancestor=$(ps -o ppid= -p "$ancestor" | tr -d ' ')
			done
			step "Stopping the $product already running"
			kill $running 2>/dev/null
			for _ in $(seq 50); do
				kill -0 $running 2>/dev/null || break
				sleep 0.1
			done
			! kill -0 $running 2>/dev/null || fail "The $product already running did not quit"
		fi

		step "Launching $product (Ctrl-C stops it)"
		notify "$scheme is running on $device"
		OS_ACTIVITY_DT_MODE=YES "$executable" &
		app_pid=$!
		trap 'kill "$app_pid" 2>/dev/null; wait "$app_pid" 2>/dev/null; step "Stopped"; exit 130' INT
		wait "$app_pid"
		status=$?
		trap - INT
		step "$scheme exited ($status)"
		exit "$status"
	fi

	bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist") \
		|| fail "$product has no bundle identifier"

	step "Installing $product on $device"
	xcrun simctl bootstatus "$udid" -b >/dev/null || fail "Could not boot $device"
	xcrun simctl install "$udid" "$app" || fail "Could not install $product on $device"

	step "Launching $bundle_id (Ctrl-C stops it)"
	trap 'xcrun simctl terminate "$udid" "$bundle_id" >/dev/null 2>&1; step "Stopped"; exit 130' INT
	notify "$scheme is running on $device"
	xcrun simctl launch --console-pty --terminate-running-process "$udid" "$bundle_id"
	status=$?
	trap - INT
	step "$scheme exited ($status)"
	"""#
}
