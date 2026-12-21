#!/bin/bash
# Local inventory only. Never start a service, capture audio or request permission.
set -eu
cd "$(dirname "$0")/.."
failed=0
ok()   { printf '[OK] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*"; }
fix()  { printf '[FIX] %s\n' "$*"; failed=1; }

arch=$(uname -m)
os=$(sw_vers -productVersion)
if [[ "$arch" == arm64 ]]; then ok "Apple Silicon"; else fix "Use an Apple Silicon Mac and a native terminal (arch -arm64 /bin/zsh)"; fi
if (( ${os%%.*} >= 26 )); then ok "macOS $os"; else fix "macOS 26+ required. Run softwareupdate --list"; fi
if ! xcode-select -p >/dev/null 2>&1 || ! version=$(/usr/bin/swift --version 2>/dev/null); then
  fix "Install Command Line Tools with xcode-select --install"
elif [[ $version =~ Swift\ version\ ([0-9]+) ]] && (( BASH_REMATCH[1] >= 6 )); then
  ok "${version%%$'\n'*}"
else
  fix "Install Swift 6+ with the latest Command Line Tools in System Settings > Software Update"
fi

if identities=$(security find-identity -v -p codesigning 2>/dev/null); then
  if [[ -n ${JARVIS_SIGN_ID:-} ]]; then
    if [[ $JARVIS_SIGN_ID != '-' ]] && grep -Fiq -- "$JARVIS_SIGN_ID" <<<"$identities"; then
      ok "JARVIS_SIGN_ID found"
    else
      warn "Cannot verify override. Check security find-identity -v -p codesigning or unset JARVIS_SIGN_ID"
    fi
  elif [[ $identities == *'"Apple Development:'* ]]; then
    ok "Signing with Apple Development"
  elif [[ -f "$HOME/Library/Keychains/jarvis-signing.keychain-db" && -f "$HOME/Library/Keychains/.jarvis-signing-password" ]]; then
    ok "Local signing files present. make app will unlock and verify them"
  else
    warn "make app will create a local signing identity. No Apple Developer account needed"
  fi
else
  fix "Check signing access with security find-identity -v -p codesigning"
fi

for cli in t3 claude codex agy; do
  if [[ -x "$HOME/.local/bin/$cli" ]] ||
    [[ "$cli" != t3 && ( -x "/opt/homebrew/bin/$cli" || -x "/usr/local/bin/$cli" ) ]]; then
    ok "Optional coding agent installed: $cli"
  elif type -P "$cli" >/dev/null; then
    warn "$cli found outside default locations. Set CLI path in Settings > Coding agents"
  else
    warn "Optional coding agent absent: $cli"
  fi
done
if command -v ollama >/dev/null; then
  ok "Ollama CLI installed"
  manifests="${OLLAMA_MODELS:-$HOME/.ollama/models}/manifests/registry.ollama.ai/library"
  for file in "$manifests"/*/*; do
    [[ -f "$file" ]] || continue
    model=${file#"$manifests"/}
    ok "Local Ollama manifest ${model/\//:}"
  done
  [[ -f "$manifests/qwen3.5/4b" || -f "$manifests/qwen3.5/9b" ]] || warn "Optional Qwen missing. Pull the official tag (https://ollama.com/library/qwen3.5) with: ollama pull qwen3.5:4b"
else warn "Optional Ollama absent. Install from https://ollama.com/download or 'brew install ollama', start 'brew services start ollama' (or 'ollama serve'), then run 'ollama pull qwen3.5:4b'"; fi

if (( failed == 0 )); then
  if ! /usr/bin/swift - <<'SWIFT'
import CoreAudio
import Foundation
import FoundationModels

let model = SystemLanguageModel.default.availability
if model == .available {
  print("[OK] Apple FoundationModels available")
} else {
  print("[WARN] FoundationModels \(model). Check System Settings > Apple Intelligence & Siri")
}
func address(_ key: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
  .init(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func channels(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Int {
  var a = address(kAudioDevicePropertyStreamConfiguration, scope)
  var size: UInt32 = 0
  guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
  let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
  defer { raw.deallocate() }
  guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return 0 }
  return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    .reduce(0) { $0 + Int($1.mNumberChannels) }
}
let system = AudioObjectID(kAudioObjectSystemObject)
var a = address(kAudioHardwarePropertyDevices)
var size: UInt32 = 0
var hasInput = false, hasOutput = false
if AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 {
  var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
  if AudioObjectGetPropertyData(system, &a, 0, nil, &size, &devices) == noErr {
    for id in devices {
      var key = address(kAudioObjectPropertyName)
      var name: Unmanaged<CFString>?
      var length = UInt32(MemoryLayout.size(ofValue: name))
      guard AudioObjectGetPropertyData(id, &key, 0, nil, &length, &name) == noErr, let name else { continue }
      let input = channels(id, kAudioDevicePropertyScopeInput)
      let output = channels(id, kAudioDevicePropertyScopeOutput)
      hasInput = hasInput || input > 0
      hasOutput = hasOutput || output > 0
      let label = name.takeRetainedValue()
      if input + output > 0 { print("[OK] \(label) (\(input) in / \(output) out)") }
    }
  }
}
if !hasInput || !hasOutput { print("[WARN] Check input and output devices with open -a 'Audio MIDI Setup'") }
print("[OK] Multi-channel USB inputs automatically bypass voice processing. Jarvis mixes channels 1 and 2 unless you pick one in Settings.")
SWIFT
  then fix "Check the selected SDK with xcrun --show-sdk-version. Install macOS SDK 26+ and retry make doctor"; fi
fi
exit "$failed"
