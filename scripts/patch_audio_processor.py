"""Install the checked-in PCM processor in the pinned just_audio Android plugin.

Run after flutter pub get and before Gradle. The CI runner's package cache is
disposable; no Dart dependency, lockfile or unrelated plugin is changed.
"""
import json
import re
from pathlib import Path
from urllib.parse import urlparse, unquote

config = Path(".dart_tool/package_config.json").resolve()
package_config = json.loads(config.read_text(encoding="utf-8"))
matches = [p for p in package_config["packages"] if p["name"] == "just_audio"]
if len(matches) != 1:
    raise RuntimeError("Expected one resolved just_audio package")
uri = urlparse(matches[0]["rootUri"])
if uri.scheme == "file":
    package = Path(unquote(uri.path))
elif not uri.scheme:
    package = (config.parent / unquote(uri.path)).resolve()
else:
    raise RuntimeError("Unexpected just_audio root URI")
if not re.search(r"(?m)^version:\s*0\.10\.6\s*$", (package / "pubspec.yaml").read_text()):
    raise RuntimeError("PCM integration requires pinned just_audio 0.10.6")
java = package / "android/src/main/java/com/ryanheise/just_audio"
player = java / "AudioPlayer.java"
source = player.read_text(encoding="utf-8")
marker = "// Soundboard PCM EQ integration"
if marker not in source:
    def replace(old, new):
        global source
        if source.count(old) != 1:
            raise RuntimeError("Unexpected just_audio source: " + old[:120])
        source = source.replace(old, new, 1)

    replace("    private ExoPlayer player;",
            "    " + marker + "\n    private final SoundboardEqProcessor soundboardEq = new SoundboardEqProcessor();\n    private ExoPlayer player;")
    replace("    private void setAudioSessionId(int audioSessionId) {",
            "    private void setAudioSessionId(int audioSessionId) {\n        soundboardEq.bindSession(audioSessionId);")
    replace("                Renderer[] defaultRenderers = new DefaultRenderersFactory(context)\n",
            """                Renderer[] defaultRenderers = new DefaultRenderersFactory(context) {
                    @Override
                    protected androidx.media3.exoplayer.audio.AudioSink buildAudioSink(
                            Context sinkContext, boolean enableFloatOutput,
                            boolean enableAudioTrackPlaybackParams) {
                        return new androidx.media3.exoplayer.audio.DefaultAudioSink.Builder(sinkContext)
                            .setEnableFloatOutput(false)
                            .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                            .setAudioProcessors(new androidx.media3.common.audio.AudioProcessor[]{soundboardEq})
                            .build();
                    }
                }
""")
    replace("    public void dispose() {",
            "    public void dispose() {\n        soundboardEq.unbindSession();")
    player.write_text(source, encoding="utf-8")
for name in ("SoundboardEqProcessor.java", "SoundboardEqDsp.java", "SoundboardEqBridge.java"):
    (java / name).write_text((Path("scripts") / name).read_text(encoding="utf-8"), encoding="utf-8")
print("Installed per-player PCM EQ; stock just_audio transport and Sonic playback parameters retained.")
