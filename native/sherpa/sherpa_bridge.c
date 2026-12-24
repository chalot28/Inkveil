#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "c-api.h"

void* inkveil_sherpa_create(
    const char* encoder,
    const char* decoder,
    const char* joiner,
    const char* tokens,
    int32_t num_threads
) {
  SherpaOnnxOfflineRecognizerConfig config;
  memset(&config, 0, sizeof(config));

  config.feat_config.sample_rate = 16000;
  config.feat_config.feature_dim = 80;

  config.model_config.transducer.encoder = encoder;
  config.model_config.transducer.decoder = decoder;
  config.model_config.transducer.joiner = joiner;
  config.model_config.tokens = tokens;
  config.model_config.num_threads = num_threads > 0 ? num_threads : 2;
  config.model_config.provider = "cpu";
  config.model_config.debug = 0;

  config.decoding_method = "greedy_search";
  config.max_active_paths = 4;

  return (void*)SherpaOnnxCreateOfflineRecognizer(&config);
}

char* inkveil_sherpa_decode_s16(
    void* rec_ptr,
    const int16_t* samples_s16,
    int32_t num_samples,
    int32_t sample_rate
) {
  if (!rec_ptr || !samples_s16 || num_samples <= 0) {
    return NULL;
  }

  float* samples = (float*)malloc((size_t)num_samples * sizeof(float));
  if (!samples) return NULL;

  // Normalize S16_LE PCM to [-1.0, 1.0] float32 with simple peak-boost safety
  float peak = 0.0f;
  for (int32_t i = 0; i < num_samples; ++i) {
    float v = (float)samples_s16[i] / 32768.0f;
    samples[i] = v;
    float av = v < 0.0f ? -v : v;
    if (av > peak) peak = av;
  }

  // Automatic gentle gain normalization for quiet laptop mics (e.g. 27% volume)
  if (peak > 0.01f && peak < 0.55f) {
    float gain = 0.75f / peak;
    if (gain > 6.0f) gain = 6.0f;
    for (int32_t i = 0; i < num_samples; ++i) {
      float v = samples[i] * gain;
      if (v > 1.0f) v = 1.0f;
      if (v < -1.0f) v = -1.0f;
      samples[i] = v;
    }
  }

  const SherpaOnnxOfflineRecognizer* rec =
      (const SherpaOnnxOfflineRecognizer*)rec_ptr;
  const SherpaOnnxOfflineStream* stream = SherpaOnnxCreateOfflineStream(rec);
  if (!stream) {
    free(samples);
    return NULL;
  }

  SherpaOnnxAcceptWaveformOffline(stream, sample_rate, samples, num_samples);
  free(samples);

  SherpaOnnxDecodeOfflineStream(rec, stream);
  const SherpaOnnxOfflineRecognizerResult* res =
      SherpaOnnxGetOfflineStreamResult(stream);

  char* out = NULL;
  if (res && res->text) {
    size_t len = strlen(res->text);
    out = (char*)malloc(len + 1);
    if (out) {
      memcpy(out, res->text, len + 1);
    }
  }

  if (res) SherpaOnnxDestroyOfflineRecognizerResult(res);
  SherpaOnnxDestroyOfflineStream(stream);
  return out;
}

void inkveil_sherpa_free_string(char* s) {
  if (s) free(s);
}

void inkveil_sherpa_destroy(void* rec_ptr) {
  if (rec_ptr) {
    SherpaOnnxDestroyOfflineRecognizer(
        (const SherpaOnnxOfflineRecognizer*)rec_ptr);
  }
}
