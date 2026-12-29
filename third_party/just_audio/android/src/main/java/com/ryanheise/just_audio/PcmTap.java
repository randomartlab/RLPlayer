package com.ryanheise.just_audio;

import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.TimeUnit;

/**
 * Hands copied PCM buffers from ExoPlayer's audio thread to a single analyzer
 * thread through a tiny bounded queue. The audio thread never waits for
 * analysis: when the analyzer falls behind, the oldest chunk is dropped.
 */
final class PcmTap {
    private static final class Chunk {
        final byte[] data;
        final int length;
        final long ptsUs;

        Chunk(byte[] data, int length, long ptsUs) {
            this.data = data;
            this.length = length;
            this.ptsUs = ptsUs;
        }
    }

    private final ArrayBlockingQueue<Chunk> queue = new ArrayBlockingQueue<>(24);
    private final PcmAnalyzer analyzer;
    private volatile boolean running;
    private int sampleRate;
    private int channelCount;
    private int encoding;
    private volatile Thread worker;

    PcmTap() {
        analyzer = new PcmAnalyzer(frame -> PcmSpectrumHub.onFrame(this, frame));
    }

    /** Called from the audio thread on AudioSink.configure(). */
    synchronized void configure(int sampleRate, int channelCount, int encoding) {
        if (sampleRate == this.sampleRate && channelCount == this.channelCount
                && encoding == this.encoding && running) {
            return;
        }
        this.sampleRate = sampleRate;
        this.channelCount = channelCount;
        this.encoding = encoding;
        queue.clear();
        analyzer.configure(sampleRate, channelCount, encoding);
        if (PcmAnalyzer.bytesPerSample(encoding) == 0) {
            running = false;
            return;
        }
        running = true;
        if (worker == null || !worker.isAlive()) {
            Thread t = new Thread(this::loop, "rlplayer-pcm-analyzer");
            t.setDaemon(true);
            worker = t;
            t.start();
        }
    }

    /** True when the format is analyzable and the worker is alive. */
    boolean accepts() {
        return running && PcmAnalyzer.bytesPerSample(encoding) > 0;
    }

    /** Audio thread only: copy already done by TeeAudioSink. Never blocks. */
    void offer(byte[] data, int length, long ptsUs) {
        if (!running || data == null || length <= 0) return;
        Chunk chunk = new Chunk(data, length, ptsUs);
        if (!queue.offer(chunk)) {
            queue.poll();
            queue.offer(chunk);
        }
    }

    /** Audio thread: forget what was queued before a seek and mark the next frame reset. */
    void flush() {
        queue.clear();
        synchronized (analyzer) {
            analyzer.reset();
        }
    }

    void release() {
        running = false;
        queue.clear();
        Thread t = worker;
        worker = null;
        if (t != null) t.interrupt();
    }

    private void loop() {
        while (true) {
            if (!running) {
                Thread current = Thread.currentThread();
                if (current != worker) return;
                // Released or reconfigured to an unsupported format: park briefly.
                try {
                    Thread.sleep(20);
                } catch (InterruptedException e) {
                    if (current != worker) return;
                }
                continue;
            }
            try {
                Chunk chunk = queue.poll(100, TimeUnit.MILLISECONDS);
                if (chunk == null) continue;
                if (!running) continue;
                analyzer.feed(chunk.data, chunk.length, chunk.ptsUs);
            } catch (InterruptedException e) {
                if (Thread.currentThread() != worker) return;
            }
        }
    }
}
