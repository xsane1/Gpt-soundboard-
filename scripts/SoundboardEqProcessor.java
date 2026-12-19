package com.ryanheise.just_audio;

import androidx.media3.common.C;
import androidx.media3.common.audio.BaseAudioProcessor;
import androidx.media3.common.util.UnstableApi;
import java.nio.ByteBuffer;

// Each just_audio player owns its own processor. The app's existing native
// channel addresses it by the current platform audio session ID.
@UnstableApi
public final class SoundboardEqProcessor extends BaseAudioProcessor implements SoundboardEqBridge.TargetSink {

    private final SoundboardEqDsp dsp = new SoundboardEqDsp();
    private volatile SoundboardEqDsp.Target target = SoundboardEqDsp.FLAT;
    private int session;

    void bindSession(int id) {
        if (id == session) return;
        SoundboardEqBridge.unregister(session, this);
        session = id;
        SoundboardEqBridge.register(id, this);
    }

    void unbindSession() {
        bindSession(0);
        target = SoundboardEqDsp.FLAT;
    }

    @Override
    public void updateTarget(double bass, double mid, double treble) {
        target = new SoundboardEqDsp.Target(bass, mid, treble);
    }

    @Override
    protected AudioFormat onConfigure(AudioFormat input) {
        // DefaultAudioSink converts decoded PCM to 16 bit before this stage.
        // Never fail playback for an unsupported format.
        return input.encoding == C.ENCODING_PCM_16BIT ? input : AudioFormat.NOT_SET;
    }

    @Override
    protected void onFlush() {
        if (inputAudioFormat != AudioFormat.NOT_SET) {
            dsp.configure(inputAudioFormat.sampleRate, inputAudioFormat.channelCount, target);
        }
    }

    @Override
    public void queueInput(ByteBuffer input) {
        if (!input.hasRemaining()) return;
        ByteBuffer out = replaceOutputBuffer(input.remaining());
        dsp.process(input, out, target);
        out.flip();
    }
}
