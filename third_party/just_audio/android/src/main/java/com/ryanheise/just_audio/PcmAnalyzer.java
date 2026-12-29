package com.ryanheise.just_audio;

import java.util.Arrays;

/**
 * Turns a stream of decoded PCM into presentation-ready audio features:
 * absolute RMS loudness, 24 log-spaced band levels (30 Hz..16 kHz) and a
 * stereo balance value. Pure Java so it can run in a plain JVM test.
 *
 * All methods are synchronized: feed() runs on the analyzer thread while the
 * audio thread may call reset() from AudioSink.flush()/reset().
 */
public final class PcmAnalyzer {
    public static final int BAND_COUNT = 24;
    public static final int FFT_SIZE = 2048;

    public static final class Frame {
        public final double rmsDb;
        public final double[] bands;
        public final double balance;
        public final long tUs;
        public final long seq;
        public final boolean isReset;

        Frame(double rmsDb, double[] bands, double balance, long tUs, long seq, boolean isReset) {
            this.rmsDb = rmsDb;
            this.bands = bands;
            this.balance = balance;
            this.tUs = tUs;
            this.seq = seq;
            this.isReset = isReset;
        }
    }

    public interface FrameListener {
        void onFrame(Frame frame);
    }

    private static final double[] HANN = new double[FFT_SIZE];
    static {
        for (int i = 0; i < FFT_SIZE; i++) {
            HANN[i] = 0.5 - 0.5 * Math.cos(2.0 * Math.PI * i / (FFT_SIZE - 1));
        }
    }

    private final FrameListener listener;

    private int sampleRate;
    private int channelCount;
    private int encoding;
    private int bytesPerSample;
    private int frameSizeBytes;
    private int hopSamples;
    private boolean configured;

    private final float[] ring = new float[FFT_SIZE];
    private int ringPos;
    private int ringFilled;

    private double sumSqAll;
    private double leftSq;
    private double rightSq;
    private int samplesInHop;
    private int framesInHop;
    private long seq;
    private boolean pendingReset = true;

    private final double[] fftRe = new double[FFT_SIZE];
    private final double[] fftIm = new double[FFT_SIZE];
    private final int[][] bandBins = new int[BAND_COUNT][];

    public PcmAnalyzer(FrameListener listener) {
        this.listener = listener;
    }

    /** Call whenever the audio sink is configured for a new output format. */
    public synchronized void configure(int sampleRate, int channelCount, int encoding) {
        this.sampleRate = sampleRate;
        this.channelCount = channelCount;
        this.encoding = encoding;
        this.bytesPerSample = bytesPerSample(encoding);
        this.configured = sampleRate > 0 && channelCount > 0 && bytesPerSample > 0;
        if (!configured) return;
        this.frameSizeBytes = bytesPerSample * channelCount;
        this.hopSamples = Math.max(64, Math.min(FFT_SIZE, (int) Math.round(sampleRate * 0.020)));
        buildBandBins();
        clearState();
        pendingReset = true;
    }

    /** Forget buffered audio after a seek/flush. The next frame carries isReset. */
    public synchronized void reset() {
        clearState();
        pendingReset = true;
    }

    private void clearState() {
        Arrays.fill(ring, 0f);
        ringPos = 0;
        ringFilled = 0;
        sumSqAll = 0;
        leftSq = 0;
        rightSq = 0;
        samplesInHop = 0;
        framesInHop = 0;
    }

    private void buildBandBins() {
        final int bins = FFT_SIZE / 2;
        final int[] edges = new int[BAND_COUNT + 1];
        final double nyquist = sampleRate / 2.0;
        final double maxHz = Math.min(16000.0, nyquist * 0.98);
        for (int i = 0; i <= BAND_COUNT; i++) {
            final double hz = 30.0 * Math.pow(maxHz / 30.0, i / (double) BAND_COUNT);
            edges[i] = Math.max(1, Math.min(bins - 1, (int) Math.round(hz * FFT_SIZE / sampleRate)));
        }
        for (int b = 0; b < BAND_COUNT; b++) {
            final int lo = edges[b];
            final int hi = Math.max(edges[b + 1], lo + 1);
            bandBins[b] = new int[Math.max(1, hi - lo)];
            for (int j = 0; j < bandBins[b].length; j++) {
                bandBins[b][j] = Math.max(1, lo + j);
            }
        }
    }

    /**
     * Feed one decoded buffer. data[0..length) holds little-endian PCM in the
     * encoding passed to configure(); ptsUs is the presentation time of the
     * first sample in the buffer.
     */
    public synchronized void feed(byte[] data, int length, long ptsUs) {
        if (!configured || data == null || length < frameSizeBytes) return;
        final int frames = length / frameSizeBytes;
        for (int f = 0; f < frames; f++) {
            final int base = f * frameSizeBytes;
            double mono = 0;
            for (int c = 0; c < channelCount; c++) {
                final float v = decode(data, base + c * bytesPerSample);
                final double sq = (double) v * v;
                sumSqAll += sq;
                if (c == 0) leftSq += sq;
                if (c == 1) rightSq += sq;
                mono += v;
            }
            mono /= channelCount;
            ring[ringPos] = (float) mono;
            ringPos = (ringPos + 1) % FFT_SIZE;
            if (ringFilled < FFT_SIZE) ringFilled++;
            samplesInHop++;
            framesInHop++;
            if (samplesInHop >= hopSamples) {
                final long tUs = ptsUs + (long) (((f + 1) / (double) sampleRate) * 1_000_000.0);
                emit(tUs);
                samplesInHop = 0;
            }
        }
    }

    private void emit(long tUs) {
        if (ringFilled < FFT_SIZE) {
            // 开流或 seek 后的头 2048 个样本还填不满一个 FFT 窗口。此时发出去
            // 的频带只能是 -120 dB 的假值，下一帧真值到达会被起音判定当成
            // 一次跳变（实测会在恒音轨道上误触发一次军鼓）。干脆等窗口填满
            // 再发第一帧，isReset 标记保留给这第一帧。
            sumSqAll = 0;
            leftSq = 0;
            rightSq = 0;
            samplesInHop = 0;
            framesInHop = 0;
            return;
        }
        final double rmsDb = 10.0 * Math.log10(Math.max(sumSqAll / (framesInHop * (double) channelCount), 1e-12));
        final double balance = channelCount >= 2 ? (leftSq - rightSq) / (leftSq + rightSq + 1e-9) : 0.0;
        final double[] bands = new double[BAND_COUNT];
        if (ringFilled >= FFT_SIZE) {
            // Chronological copy of the circular buffer, multiplied by Hann.
            for (int i = 0; i < FFT_SIZE; i++) {
                final int idx = (ringPos + i) % FFT_SIZE;
                fftRe[i] = ring[idx] * HANN[i];
                fftIm[i] = 0.0;
            }
            fft(fftRe, fftIm);
            final double norm = (double) FFT_SIZE * FFT_SIZE;
            for (int b = 0; b < BAND_COUNT; b++) {
                final int[] bins = bandBins[b];
                double power = 0.0;
                for (int bin : bins) {
                    power += fftRe[bin] * fftRe[bin] + fftIm[bin] * fftIm[bin];
                }
                // 频组总功率，不按 bin 数量平均：噪声类声音（踩镲/军鼓）的
                // 能量摊在许多 bin 上，按 bin 平均会把高频组压得比实际低 15–20 dB。
                bands[b] = 10.0 * Math.log10(Math.max(power / norm, 1e-12));
            }
        } else {
            Arrays.fill(bands, -120.0);
        }
        sumSqAll = 0;
        leftSq = 0;
        rightSq = 0;
        samplesInHop = 0;
        framesInHop = 0;
        seq++;
        final Frame frame = new Frame(rmsDb, bands, balance, tUs, seq, pendingReset);
        pendingReset = false;
        listener.onFrame(frame);
    }

    private float decode(byte[] d, int o) {
        switch (encoding) {
            case 3: // ENCODING_PCM_8BIT (unsigned)
                return ((d[o] & 0xFF) - 128) / 128f;
            case 2: // ENCODING_PCM_16BIT little endian
                return (short) ((d[o] & 0xFF) | (d[o + 1] << 8)) / 32768f;
            case 21: { // ENCODING_PCM_24BIT little endian
                int v = (d[o] & 0xFF) | ((d[o + 1] & 0xFF) << 8) | (d[o + 2] << 16);
                if ((v & 0x800000) != 0) v |= ~0xFFFFFF;
                return v / 8388608f;
            }
            case 22: { // ENCODING_PCM_32BIT little endian
                final long v = (d[o] & 0xFFL) | ((d[o + 1] & 0xFFL) << 8) | ((d[o + 2] & 0xFFL) << 16) | ((long) d[o + 3] << 24);
                return (float) (v / 2147483648.0);
            }
            case 4: { // ENCODING_PCM_FLOAT little endian
                final int bits = (d[o] & 0xFF) | ((d[o + 1] & 0xFF) << 8) | ((d[o + 2] & 0xFF) << 16) | (d[o + 3] << 24);
                final float v = Float.intBitsToFloat(bits);
                return Float.isFinite(v) ? v : 0f;
            }
            default:
                return 0f;
        }
    }

    public static int bytesPerSample(int encoding) {
        switch (encoding) {
            case 3: return 1;
            case 2: return 2;
            case 21: return 3;
            case 22: return 4;
            case 4: return 4;
            default: return 0;
        }
    }

    /** In-place iterative radix-2 FFT. */
    static void fft(double[] re, double[] im) {
        final int n = re.length;
        for (int i = 1, j = 0; i < n; i++) {
            int bit = n >> 1;
            for (; (j & bit) != 0; bit >>= 1) j ^= bit;
            j ^= bit;
            if (i < j) {
                double t = re[i]; re[i] = re[j]; re[j] = t;
                t = im[i]; im[i] = im[j]; im[j] = t;
            }
        }
        for (int len = 2; len <= n; len <<= 1) {
            final double ang = -2.0 * Math.PI / len;
            final double wRe = Math.cos(ang);
            final double wIm = Math.sin(ang);
            for (int i = 0; i < n; i += len) {
                double curRe = 1.0;
                double curIm = 0.0;
                final int half = len >> 1;
                for (int j = 0; j < half; j++) {
                    final int a = i + j;
                    final int b = a + half;
                    final double vRe = re[b] * curRe - im[b] * curIm;
                    final double vIm = re[b] * curIm + im[b] * curRe;
                    re[b] = re[a] - vRe;
                    im[b] = im[a] - vIm;
                    re[a] += vRe;
                    im[a] += vIm;
                    final double nextRe = curRe * wRe - curIm * wIm;
                    curIm = curRe * wIm + curIm * wRe;
                    curRe = nextRe;
                }
            }
        }
    }
}
