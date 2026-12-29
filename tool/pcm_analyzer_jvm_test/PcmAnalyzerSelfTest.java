package com.ryanheise.just_audio;

import java.io.ByteArrayOutputStream;
import java.util.ArrayList;
import java.util.List;

/** Plain-JVM self test for the PCM analyzer: no Android or JUnit required. */
public final class PcmAnalyzerSelfTest {
    private static int checks;

    private static void check(boolean ok, String what) {
        checks++;
        if (!ok) throw new AssertionError(what);
    }

    private static void near(double actual, double expected, double tol, String what) {
        if (Math.abs(actual - expected) > tol) {
            throw new AssertionError(what + ": expected " + expected + " ±" + tol + " but was " + actual);
        }
        checks++;
    }

    private static byte[] tone(int encoding, int channels, int frames, double hz, double sampleRate,
                               double ampL, double ampR, double startPhase) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        for (int i = 0; i < frames; i++) {
            double phase = startPhase + 2 * Math.PI * hz * i / sampleRate;
            for (int c = 0; c < channels; c++) {
                double amp = c == 0 ? ampL : ampR;
                double v = Math.sin(phase) * amp;
                putSample(out, encoding, v);
            }
        }
        return out.toByteArray();
    }

    private static void putSample(ByteArrayOutputStream out, int enc, double v) {
        switch (enc) {
            case 2: { int s = (int) Math.round(v * 32767); out.write(s & 0xFF); out.write((s >> 8) & 0xFF); break; }
            case 3: { int s = (int) Math.round(v * 127) + 128; out.write(s & 0xFF); break; }
            case 21: { int s = (int) Math.round(v * 8388607); out.write(s & 0xFF); out.write((s >> 8) & 0xFF); out.write((s >> 16) & 0xFF); break; }
            case 22: { long s = Math.round(v * 2147483647.0); for (int b = 0; b < 4; b++) out.write((int) ((s >> (8 * b)) & 0xFF)); break; }
            case 4: { int bits = Float.floatToIntBits((float) v); for (int b = 0; b < 4; b++) out.write((bits >> (8 * b)) & 0xFF); break; }
            default: throw new IllegalArgumentException("enc " + enc);
        }
    }

    private static final class Run {
        final List<PcmAnalyzer.Frame> frames = new ArrayList<>();
        PcmAnalyzer analyzer;
    }

    private static Run run(int sr, int ch, int enc, byte[] data, int chunkBytes) {
        Run r = new Run();
        r.analyzer = new PcmAnalyzer(r.frames::add);
        r.analyzer.configure(sr, ch, enc);
        int off = 0;
        while (off < data.length) {
            int len = Math.min(chunkBytes, data.length - off);
            byte[] part = new byte[len];
            System.arraycopy(data, off, part, 0, len);
            r.analyzer.feed(part, len, (long) ((off / (double) (PcmAnalyzer.bytesPerSample(enc) * ch)) * 1e6 / sr));
            off += len;
        }
        return r;
    }

    private static PcmAnalyzer.Frame last(Run r) {
        check(!r.frames.isEmpty(), "analyzer must emit frames");
        return r.frames.get(r.frames.size() - 1);
    }

    public static void main(String[] args) {
        final int sr = 48000;
        final int sec = 2 * sr;

        // 1 s full-scale float stereo 1 kHz, fed in awkward chunk sizes.
        Run full = run(sr, 2, 4, tone(4, 2, sec, 1000, sr, 1.0, 1.0, 0), 4096 * 8 - 8);
        check(full.frames.size() >= 95, "about 50 frames per second");
        near(last(full).rmsDb, -3.01, 0.15, "full-scale sine RMS");
        near(last(full).balance, 0.0, 0.001, "equal stereo balance");
        check(Math.abs(last(full).tUs - 1_980_000) < 60_000, "timestamp advances in media time");
        int peakBand = 0;
        for (int i = 1; i < PcmAnalyzer.BAND_COUNT; i++) {
            if (last(full).bands[i] > last(full).bands[peakBand]) peakBand = i;
        }
        check(peakBand >= 12 && peakBand <= 15, "1 kHz FFT peak lands in band " + peakBand);
        check(last(full).bands[peakBand] > last(full).bands[2] + 30, "tone stands far above distant bands");

        // Quarter amplitude: 20log10(0.25/sqrt(2)) = -15.05 dBFS.
        Run quarter = run(sr, 2, 4, tone(4, 2, sec, 1000, sr, 0.25, 0.25, 0), 4096 * 8);
        near(last(quarter).rmsDb, -15.05, 0.2, "quarter-scale sine RMS");

        // Stereo balance hard left / hard right.
        Run left = run(sr, 2, 4, tone(4, 2, sr, 1000, sr, 1.0, 0, 0), 4096 * 8);
        near(last(left).balance, 1.0, 0.002, "hard-left balance");
        Run right = run(sr, 2, 4, tone(4, 2, sr, 1000, sr, 0.0, 1.0, 0), 4096 * 8);
        near(last(right).balance, -1.0, 0.002, "hard-right balance");
        Run mono = run(sr, 1, 2, tone(2, 1, sr, 1000, sr, 1.0, 0, 0), 8192);
        near(last(mono).balance, 0.0, 0.0001, "mono has no direction");

        // 16 / 24 / 32-bit integer coverage at 44.1 kHz.
        double r16 = last(run(44100, 1, 2, tone(2, 1, 44100, 440, 44100, 0.5, 0, 0), 4800)).rmsDb;
        double r24 = last(run(44100, 1, 21, tone(21, 1, 44100, 440, 44100, 0.5, 0, 0), 4800)).rmsDb;
        double r32 = last(run(44100, 1, 22, tone(22, 1, 44100, 440, 44100, 0.5, 0, 0), 4800)).rmsDb;
        near(r16, -9.03, 0.2, "16-bit half-scale RMS");
        near(r24, r16, 0.15, "24-bit agrees with 16-bit");
        near(r32, r16, 0.15, "32-bit agrees with 16-bit");

        // Reset emits a reset frame and restores time/seq continuity.
        Run reset = run(sr, 2, 4, tone(4, 2, sr, 1000, sr, 0.25, 0.25, 0), 8192);
        long lastSeq = last(reset).seq;
        int beforeReset = reset.frames.size();
        reset.analyzer.reset();
        byte[] more = tone(4, 2, 4096, 1000, sr, 0.25, 0.25, 0);
        reset.analyzer.feed(more, more.length, 0);
        check(reset.frames.size() > beforeReset, "frames continue after reset");
        PcmAnalyzer.Frame firstAfter = reset.frames.get(beforeReset);
        check(firstAfter.isReset, "first frame after reset is flagged");
        check(firstAfter.seq == lastSeq + 1, "seq keeps increasing across reset");
        check(firstAfter.tUs < 100_000, "timestamp restarts from new buffer pts");

        // Constant frames stay flat (no flux mechanics, but balance/loudness sanity).
        Run silence = run(sr, 2, 4, new byte[4096 * 8], 8192);
        check(last(silence).rmsDb < -100, "digital silence is below -100 dBFS");

        System.out.println("PCM_JVM_SELF_TEST_PASSED checks=" + checks);
    }
}
