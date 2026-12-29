package com.ryanheise.just_audio;

import androidx.media3.common.Format;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.ForwardingAudioSink;
import java.nio.ByteBuffer;

/**
 * Wraps Media3's default AudioSink. Every decoded PCM buffer is duplicated
 * before playback; the copy is handed to the analyzer and the original buffer
 * reaches the delegate untouched (same position, limit, and bytes).
 */
final class TeeAudioSink extends ForwardingAudioSink {
    private final PcmTap tap = new PcmTap();
    private long bytesPerSecond;
    private ByteBuffer lastBuffer;
    private int firstPosition;
    private int lastBefore;
    private long firstPtsUs;

    TeeAudioSink(AudioSink delegate) {
        super(delegate);
    }

    @Override
    public void configure(Format inputFormat, int specifiedBufferSize, int[] outputChannels)
            throws AudioSink.ConfigurationException {
        super.configure(inputFormat, specifiedBufferSize, outputChannels);
        tap.configure(inputFormat.sampleRate, inputFormat.channelCount, inputFormat.pcmEncoding);
        bytesPerSecond = (long) inputFormat.sampleRate * inputFormat.channelCount * PcmAnalyzer.bytesPerSample(inputFormat.pcmEncoding);
        lastBuffer = null;
        PcmSpectrumHub.setActiveTap(tap);
    }

    @Override
    public boolean handleBuffer(ByteBuffer inputBuffer, long presentationTimeUs, int encodedAccessUnitCount)
            throws AudioSink.InitializationException, AudioSink.WriteException {
        byte[] bytes = null;
        int before = 0;
        long offsetPtsUs = presentationTimeUs;
        if (inputBuffer != null) {
            before = inputBuffer.position();
            if (inputBuffer != lastBuffer || before < lastBefore) {
                lastBuffer = inputBuffer;
                firstPosition = before;
                firstPtsUs = presentationTimeUs;
            }
            lastBefore = before;
            offsetPtsUs = firstPtsUs + (bytesPerSecond > 0
                    ? (long) ((before - firstPosition) * 1_000_000L / bytesPerSecond) : 0L);
            if (PcmSpectrumHub.wantsTap(tap) && tap.accepts()) {
                ByteBuffer copy = inputBuffer.duplicate();
                final int remaining = copy.remaining();
                if (remaining > 0 && remaining <= 4 << 20) {
                    bytes = new byte[remaining];
                    copy.get(bytes);
                }
            }
        }
        // DefaultAudioSink 会把一个较大的解码 buffer 分多次写进声卡：未放完时它
        // 已推进 position 并返回 false，最后一段才返回 true。所以不能只看返回值，
        // 也不能只拷最后一次；这里按 super 实际推进的字节数只交出本次被消费的那段。
        final boolean handled = super.handleBuffer(inputBuffer, presentationTimeUs, encodedAccessUnitCount);
        if (bytes != null && inputBuffer != null) {
            final int consumed = inputBuffer.position() - before;
            if (consumed > 0) {
                final int n = Math.min(consumed, bytes.length);
                tap.offer(bytes, n, offsetPtsUs);
            }
        }
        return handled;
    }

    @Override
    public void flush() {
        tap.flush();
        super.flush();
    }

    @Override
    public void reset() {
        tap.flush();
        super.reset();
    }

    @Override
    public void release() {
        tap.release();
        lastBuffer = null;
        PcmSpectrumHub.clearActiveTap(tap);
        super.release();
    }
}
