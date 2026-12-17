#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
temp="$(mktemp -d "${TMPDIR:-/tmp}/glide-test.XXXXXXXX")"
flags=(-swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "${SWIFT_MODULE_CACHE:-$temp/cache}")
swiftc "${flags[@]}" Sources/{Core,PlanAPI,PlanAccount,PlanLogin,Desktop,Provider,Session,Voice,Preferences}.swift Tests/{DesktopChecks,VoiceChecks,ProviderChecks,PlanChecks,SessionChecks,Run}.swift -o "$temp/Checks"
"$temp/Checks" "$@"
