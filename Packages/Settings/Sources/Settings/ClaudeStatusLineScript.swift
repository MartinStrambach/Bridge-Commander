/// The script Claude Code runs as its status line command while the usage limits are connected.
///
/// It lives in Claude Code's own config directory and needs nothing of this app, so the status line
/// outlives the app being moved, updated or deleted.
enum ClaudeStatusLineScript {
	/// Raise it with every change to `text`, so that of two installed versions of the app the older
	/// one does not put its script over the newer one's.
	static let version = 1

	private static let versionPrefix = "# Version "

	static func version(of text: String) -> Int? {
		text.split(separator: "\n")
			.first { $0.hasPrefix(versionPrefix) }
			.flatMap { Int($0.dropFirst(versionPrefix.count)) }
	}

	/// Written for the bash 3.2 that macOS has: it runs after every answer, and Claude Code cancels a
	/// status line command that is still running at the next one.
	///
	/// - The numbers are cut out as text. In a JSON string a quote is escaped, so `"rate_limits":`
	///   can only be the key itself. awk does it because bash's `${text#*pattern}` takes time with
	///   the square of the text's length.
	/// - Each session has a file per limit, written only when the numbers changed: the file's date is
	///   then when they were new, although an idle session keeps reporting its old ones.
	/// - A file is written beside its place and renamed, so a run cancelled half-way leaves the old
	///   numbers standing. What such runs leave behind goes with the files of old sessions.
	/// - The original command replaces the script (`exec`), so a cancel reaches it and its exit
	///   status is the script's. `/bin/sh -c` is how Claude Code runs a command itself.
	/// - The variables have a prefix so as not to change one the original finds in its environment.
	static let text = #"""
	#!/bin/bash
	# Saves Claude Code's usage limits for Bridge Commander, then runs your own status line command,
	# which is the last argument of the command in settings.json that runs this. Bridge Commander put
	# both there; to take them out, use Settings > Terminal > Claude Usage Limits > Disconnect, or put
	# your command back as statusLine.command yourself. Without this file your command still runs.
	# Version 1

	# A POSIXLY_CORRECT in the environment makes bash refuse `<(`, and is lost by turning that off.
	bc_posix_is_set=${POSIXLY_CORRECT+1}
	bc_posix=${POSIXLY_CORRECT-}
	set +o posix

	bc_input=$(/bin/cat; printf x)
	bc_input=${bc_input%x}

	[[ $bc_input != *'"rate_limits":'* ]] || (
		umask 077
		export LC_ALL=C
		bc_usage=${0%/*}/usage
		printf '%s' "$bc_input" | /usr/bin/awk '
			# The text after a key, or nothing without it.
			function after(text, key) {
				key = "\"" key "\":"
				return index(text, key) ? substr(text, index(text, key) + length(key)) : ""
			}
			BEGIN { RS = "\001" }
			NR == 1 {
				session = substr(after($0, "session_id"), 2, 200)
				print substr(session, 1, index(session, "\"") - 1)
				limits = substr(after($0, "rate_limits"), 1, 4000)
				count = split("five_hour seven_day spend_limit", names, " ")
				for (i = 1; i <= count; i++) {
					value = after(limits, names[i])
					sub(/^ /, "", value)
					end = index(value, "}")
					if (substr(value, 1, 1) != "{" || !end) continue
					value = substr(value, 1, end)
					gsub(/\n/, " ", value)
					print names[i], value
				}
			}
		' | {
			IFS= read -r bc_session
			case $bc_session in '' | *[!A-Za-z0-9_-]*) exit ;; esac

			bc_is_new=
			while read -r bc_limit bc_value; do
				bc_file=$bc_usage/$bc_session.$bc_limit.json
				bc_known=
				if [ -f "$bc_file" ]; then
					IFS= read -r bc_known < "$bc_file"
				else
					bc_is_new=1
				fi
				[ "$bc_known" != "$bc_value" ] || continue

				bc_temporary=$bc_usage/.$bc_session.$bc_limit.$$
				printf '%s\n' "$bc_value" > "$bc_temporary" && /bin/mv -f "$bc_temporary" "$bc_file"
			done

			[ -z "$bc_is_new" ] || /usr/bin/find "$bc_usage" -type f -mtime +31 -delete
		}
	) < /dev/null > /dev/null 2>&1

	[ $# -gt 0 ] || exit 0
	exec < <(printf '%s' "$bc_input" 2> /dev/null)
	[ -z "$bc_posix_is_set" ] || export POSIXLY_CORRECT="$bc_posix"
	exec /bin/sh -c "$1"

	"""#
}
