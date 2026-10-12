import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'letterbox.dart';

/// Input for [buildInputBytes]. Must stay sendable to a `compute()` isolate.
@immutable
class InputBuildRequest {
  const InputBuildRequest({
    required this.rgbBytes,
    required this.width,
    required this.height,
    required this.isInt8,
    required this.scale,
    required this.zeroPoint,
  });

  /// `width * height * 3` bytes, RGB, row-major.
  final Uint8List rgbBytes;
  final int width;
  final int height;
  final bool isInt8;

  /// Input quantization (used only when [isInt8]).
  final double scale;
  final int zeroPoint;
}

/// Builds the model's `[1, H, W, 3]` input tensor as raw bytes, ready for
/// `Interpreter.runInference`.
///
/// int8 models get `round(v / 255 / scale + zeroPoint)` clamped to the int8
/// range; float32 models get `v / 255`. This is the flat equivalent of the
/// nested-list tensor `Interpreter.run` would flatten, without allocating a
/// list per pixel. Top-level so it can run in `compute()`.
Uint8List buildInputBytes(InputBuildRequest r) {
  final count = r.width * r.height * 3;
  final src = r.rgbBytes;

  if (r.isInt8) {
    final out = Int8List(count);
    final scale = r.scale;
    for (var i = 0; i < count; i++) {
      // Same expression as the old nested-list path, so rounding is identical.
      final q = (src[i] / 255.0 / scale + r.zeroPoint).round();
      out[i] = q < -128 ? -128 : (q > 127 ? 127 : q);
    }
    return out.buffer.asUint8List();
  }

  final out = Float32List(count);
  for (var i = 0; i < count; i++) {
    out[i] = src[i] / 255.0;
  }
  return out.buffer.asUint8List();
}

/// Input for [letterboxToInput]. Must stay sendable to a `compute()` isolate.
@immutable
class LetterboxInputRequest {
  const LetterboxInputRequest({
    required this.rgbBytes,
    required this.sourceWidth,
    required this.sourceHeight,
    required this.letterbox,
    required this.isInt8,
    required this.scale,
    required this.zeroPoint,
  });

  /// `sourceWidth * sourceHeight * 3` bytes, RGB, row-major.
  final Uint8List rgbBytes;
  final int sourceWidth;
  final int sourceHeight;
  final LetterboxParams letterbox;
  final bool isInt8;
  final double scale;
  final int zeroPoint;
}

/// Resizes (bilinear), letterboxes with gray 114 padding and quantizes in a
/// single pass, producing the model's `[1, S, S, 3]` input bytes. Replaces
/// the per-pixel `package:image` resize/fill/copy chain plus
/// [buildInputBytes] for the hot path. Top-level so it can run in `compute()`.
Uint8List letterboxToInput(LetterboxInputRequest r) {
  final lb = r.letterbox;
  final size = lb.inputSize;
  final sw = r.sourceWidth;
  final sh = r.sourceHeight;
  final src = r.rgbBytes;

  // 256-entry lookup: pixel value -> encoded tensor value, same expressions
  // as [buildInputBytes] so quantization stays identical.
  final Int8List? qLut;
  final Float32List? fLut;
  if (r.isInt8) {
    qLut = Int8List(256);
    fLut = null;
    for (var v = 0; v < 256; v++) {
      final q = (v / 255.0 / r.scale + r.zeroPoint).round();
      qLut[v] = q < -128 ? -128 : (q > 127 ? 127 : q);
    }
  } else {
    qLut = null;
    fLut = Float32List(256);
    for (var v = 0; v < 256; v++) {
      fLut[v] = v / 255.0;
    }
  }

  final count = size * size * 3;
  final Int8List? qOut = r.isInt8 ? Int8List(count) : null;
  final Float32List? fOut = r.isInt8 ? null : Float32List(count);
  if (qOut != null) {
    qOut.fillRange(0, count, qLut![114]);
  } else {
    fOut!.fillRange(0, count, fLut![114]);
  }

  final dw = lb.scaledWidth;
  final dh = lb.scaledHeight;
  if (dw <= 0 || dh <= 0 || sw <= 0 || sh <= 0) {
    return (qOut?.buffer ?? fOut!.buffer).asUint8List();
  }

  // Per-column sample positions (center-aligned bilinear), computed once.
  final xScale = sw / dw;
  final yScale = sh / dh;
  final x0s = Int32List(dw);
  final x1s = Int32List(dw);
  final fxs = Float32List(dw);
  for (var x = 0; x < dw; x++) {
    final fx = ((x + 0.5) * xScale - 0.5).clamp(0.0, sw - 1.0);
    final x0 = fx.floor();
    x0s[x] = x0 * 3;
    x1s[x] = (x0 + 1 < sw ? x0 + 1 : x0) * 3;
    fxs[x] = fx - x0;
  }

  for (var y = 0; y < dh; y++) {
    final fy = ((y + 0.5) * yScale - 0.5).clamp(0.0, sh - 1.0);
    final y0 = fy.floor();
    final y1 = y0 + 1 < sh ? y0 + 1 : y0;
    final wy = fy - y0;
    final row0 = y0 * sw * 3;
    final row1 = y1 * sw * 3;
    var o = ((lb.padY + y) * size + lb.padX) * 3;
    for (var x = 0; x < dw; x++) {
      final a = x0s[x];
      final b = x1s[x];
      final wx = fxs[x];
      for (var c = 0; c < 3; c++) {
        final top = src[row0 + a + c] * (1 - wx) + src[row0 + b + c] * wx;
        final bot = src[row1 + a + c] * (1 - wx) + src[row1 + b + c] * wx;
        final v = (top * (1 - wy) + bot * wy + 0.5).toInt();
        if (qOut != null) {
          qOut[o++] = qLut![v];
        } else {
          fOut![o++] = fLut![v];
        }
      }
    }
  }
  return (qOut?.buffer ?? fOut!.buffer).asUint8List();
}

/// Splits a raw `[1, channels, count]` output tensor into one list per
/// channel, dequantizing int8 output with [scale] / [zeroPoint].
///
/// [bytes] must be a copy owned by the caller, not a live view of native
/// tensor memory.
List<List<double>> parseOutputBytes(
  Uint8List bytes, {
  required bool isInt8,
  required int channels,
  required int count,
  required double scale,
  required int zeroPoint,
}) {
  final result = <List<double>>[];

  if (isInt8) {
    final values = Int8List.sublistView(bytes, 0, channels * count);
    for (var c = 0; c < channels; c++) {
      final channel = Float64List(count);
      final base = c * count;
      for (var i = 0; i < count; i++) {
        channel[i] = (values[base + i] - zeroPoint) * scale;
      }
      result.add(channel);
    }
    return result;
  }

  // float32: a fresh copy starts at offset 0 of its own buffer, so a Float32
  // view over it is always correctly aligned.
  final values = Uint8List.fromList(
    bytes,
  ).buffer.asFloat32List(0, channels * count);
  for (var c = 0; c < channels; c++) {
    result.add(Float32List.sublistView(values, c * count, (c + 1) * count));
  }
  return result;
}
