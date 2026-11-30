import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hashlib/hashlib.dart' as hashlib;
import 'package:pointycastle/digests/shake.dart';

const _outputSize = 8 * 1024 * 1024;
const _chunkSize = 64 * 1024;
const _repetitions = 3;

void main() {
  test('compares SHAKE256 implementations and input lengths', () {
    final knownPointy = _pointyOutput(Uint8List(0), 32);
    final knownHashlib = hashlib.Shake256(32).convert(Uint8List(0)).bytes;
    const emptyInputVector =
        '46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f';
    expect(_hex(knownPointy), emptyInputVector);
    expect(knownHashlib, knownPointy);

    final largestInput = Uint8List.fromList(
      List<int>.generate(512, (index) => (index * 29 + 11) & 0xff),
    );
    final outputsByInputSize = <int, Uint8List>{};
    final results = <_ImplementationResult>[];

    for (final inputBytes in [64, 512]) {
      final input = Uint8List.sublistView(largestInput, 0, inputBytes);
      final pointy = _measurePointyCastle(input);
      final hashlibResult = _measureHashlib(input);
      final hashlibStreamResult = _measureHashlibGenerator(input);

      expect(
        hashlibResult.output,
        pointy.output,
        reason: 'SHAKE256 outputs differ for a $inputBytes-byte input',
      );
      expect(
        hashlibStreamResult.output,
        pointy.output,
        reason:
            'Incremental SHAKE256 output differs for a $inputBytes-byte input',
      );
      outputsByInputSize[inputBytes] = pointy.output;
      results
        ..add(pointy)
        ..add(hashlibResult)
        ..add(hashlibStreamResult);
    }

    expect(_hex(outputsByInputSize[64]!), isNot(_hex(outputsByInputSize[512]!)),
        reason:
            'Changing the SHAKE256 input length/content must change output');

    print(
      'SHAKE256 implementations: ${_outputSize ~/ (1024 * 1024)} MiB output, '
      '$_repetitions repetitions',
    );
    print('Implementation | input bits | absorb* | total | throughput');
    for (final result in results) {
      final absorb =
          result.absorbUs == null ? 'included' : '${_ms(result.absorbUs!)} ms';
      print(
        '${result.name} | ${result.inputBytes * 8} | '
        '$absorb | ${_ms(result.totalUs)} ms | '
        '${_mibPerSecond(_outputSize, result.totalUs)} '
        'MiB/s',
      );
    }
    print(
        '* PointyCastle input absorption is shown separately; total includes it.');
  });
}

_ImplementationResult _measurePointyCastle(Uint8List input) {
  final absorbTimes = <int>[];
  final totalTimes = <int>[];
  Uint8List? output;

  for (var repetition = 0; repetition < _repetitions; repetition++) {
    final totalWatch = Stopwatch()..start();
    final digest = SHAKEDigest(256);
    final absorbWatch = Stopwatch()..start();
    digest.update(input, 0, input.length);
    absorbWatch.stop();
    absorbTimes.add(absorbWatch.elapsedMicroseconds);

    final currentOutput = Uint8List(_outputSize);
    for (var offset = 0; offset < _outputSize; offset += _chunkSize) {
      digest.doOutput(currentOutput, offset, _chunkSize);
    }
    totalWatch.stop();
    totalTimes.add(totalWatch.elapsedMicroseconds);
    output = currentOutput;
  }

  return _ImplementationResult(
    name: 'PointyCastle (64 KiB)',
    inputBytes: input.length,
    absorbUs: _median(absorbTimes),
    totalUs: _median(totalTimes),
    output: output!,
  );
}

_ImplementationResult _measureHashlib(Uint8List input) {
  final times = <int>[];
  Uint8List? output;

  for (var repetition = 0; repetition < _repetitions; repetition++) {
    final watch = Stopwatch()..start();
    final currentOutput = hashlib.Shake256(_outputSize).convert(input).bytes;
    watch.stop();
    times.add(watch.elapsedMicroseconds);
    output = currentOutput;
  }

  return _ImplementationResult(
    name: 'hashlib (one-shot)',
    inputBytes: input.length,
    absorbUs: null,
    totalUs: _median(times),
    output: output!,
  );
}

_ImplementationResult _measureHashlibGenerator(Uint8List input) {
  final times = <int>[];
  Uint8List? output;

  for (var repetition = 0; repetition < _repetitions; repetition++) {
    final watch = Stopwatch()..start();
    final iterator = hashlib.shake256generator(input).iterator;
    final currentOutput = Uint8List(_outputSize);
    for (var i = 0; i < currentOutput.length; i++) {
      if (!iterator.moveNext()) {
        throw StateError('SHAKE256 generator ended before its output length');
      }
      currentOutput[i] = iterator.current;
    }
    watch.stop();
    times.add(watch.elapsedMicroseconds);
    output = currentOutput;
  }

  return _ImplementationResult(
    name: 'hashlib (byte stream)',
    inputBytes: input.length,
    absorbUs: null,
    totalUs: _median(times),
    output: output!,
  );
}

Uint8List _pointyOutput(Uint8List input, int outputSize) {
  final output = Uint8List(outputSize);
  final digest = SHAKEDigest(256)..update(input, 0, input.length);
  digest.doOutput(output, 0, output.length);
  return output;
}

int _median(List<int> values) {
  final sorted = List<int>.from(values)..sort();
  return sorted[sorted.length ~/ 2];
}

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

String _ms(int microseconds) => (microseconds / 1000).toStringAsFixed(2);

String _mibPerSecond(int bytes, int microseconds) {
  if (microseconds == 0) return 'n/a';
  return (bytes / (1024 * 1024) * 1000000 / microseconds).toStringAsFixed(2);
}

class _ImplementationResult {
  const _ImplementationResult({
    required this.name,
    required this.inputBytes,
    required this.absorbUs,
    required this.totalUs,
    required this.output,
  });

  final String name;
  final int inputBytes;
  final int? absorbUs;
  final int totalUs;
  final Uint8List output;
}
