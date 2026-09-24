class PCMProcessor extends AudioWorkletProcessor {
  process(inputs) {
    const input = inputs[0];
    if (input && input[0]) {
      const samples = input[0];
      const copy = new Float32Array(samples.length);
      copy.set(samples);
      let sum = 0;
      for (let i = 0; i < samples.length; i += 1) sum += samples[i] * samples[i];
      this.port.postMessage({ samples: copy, rms: Math.sqrt(sum / samples.length) }, [copy.buffer]);
    }
    return true;
  }
}

registerProcessor("pcm-processor", PCMProcessor);
