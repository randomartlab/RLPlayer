package com.ryanheise.just_audio;

import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.EventChannel;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Map;

/**
 * Single bridge shared by the just_audio engine and Flutter: the analyzer
 * thread posts feature frames here, the main thread forwards them to the
 * EventChannel only while analysis is switched on and a Dart listener exists.
 */
public final class PcmSpectrumHub {
    public static final String FEATURES_CHANNEL = "dev.rlplayer/spectrum/features";
    public static final String CONTROL_CHANNEL = "dev.rlplayer/spectrum/control";

    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static volatile boolean enabled;
    private static volatile PcmTap activeTap;
    private static EventChannel.EventSink sink;
    private static boolean attached;
    private static long droppedFrames;

    private PcmSpectrumHub() {}

    public static void attach(BinaryMessenger messenger) {
        if (attached) return;
        attached = true;
        EventChannel features = new EventChannel(messenger, FEATURES_CHANNEL);
        features.setStreamHandler(new EventChannel.StreamHandler() {
            @Override
            public void onListen(Object arguments, EventChannel.EventSink events) {
                sink = events;
            }

            @Override
            public void onCancel(Object arguments) {
                sink = null;
                enabled = false;
            }
        });
        MethodChannel control = new MethodChannel(messenger, CONTROL_CHANNEL);
        control.setMethodCallHandler((MethodCall call, MethodChannel.Result result) -> {
            if ("enable".equals(call.method)) {
                boolean on = Boolean.TRUE.equals(call.arguments);
                enabled = on;
                PcmTap tap = activeTap;
                if (tap != null) tap.flush();
                droppedFrames = 0;
                result.success(on);
            } else if ("disable".equals(call.method)) {
                enabled = false;
                result.success(true);
            } else if ("stats".equals(call.method)) {
                Map<String, Object> out = new HashMap<>();
                PcmTap tap = activeTap;
                out.put("enabled", enabled);
                out.put("hasTap", tap != null);
                out.put("accepts", tap != null && tap.accepts());
                out.put("dropped", droppedFrames);
                result.success(out);
            } else {
                result.notImplemented();
            }
        });
    }

    public static void detach() {
        attached = false;
        enabled = false;
        sink = null;
        activeTap = null;
    }

    static void setActiveTap(PcmTap tap) {
        activeTap = tap;
    }

    static void clearActiveTap(PcmTap tap) {
        if (activeTap == tap) activeTap = null;
    }

    static boolean wantsTap(PcmTap tap) {
        return enabled && sink != null && activeTap == tap;
    }

    static void onFrame(PcmTap source, PcmAnalyzer.Frame frame) {
        if (!enabled || activeTap != source) return;
        final EventChannel.EventSink events = sink;
        if (events == null) return;
        final Map<String, Object> out = new HashMap<>();
        out.put("rmsDb", frame.rmsDb);
        ArrayList<Double> bands = new ArrayList<>(PcmAnalyzer.BAND_COUNT);
        for (double b : frame.bands) bands.add(b);
        out.put("bands", bands);
        out.put("balance", frame.balance);
        out.put("tUs", frame.tUs);
        out.put("seq", frame.seq);
        out.put("isReset", frame.isReset);
        MAIN.post(() -> {
            if (!enabled) return;
            EventChannel.EventSink current = sink;
            if (current == null) return;
            try {
                current.success(out);
            } catch (RuntimeException e) {
                droppedFrames++;
            }
        });
    }
}
