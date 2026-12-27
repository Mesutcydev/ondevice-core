// Modified for Token AI from Liquid4All/lfm3-metal 2ac2333bb1 (LFM Open License v1.0, see LICENSES/LFM3-Metal-LFM-Open-1.0.txt): on_token can
// stop a run, the prompt runs in chunks and reuses the last prompt's prefix, top_p, prefill-only runs.
//
// lfm.h: the engine as a library, for the iOS app (lfm.mm built with LFM_LIB). One call at a time per engine.
#pragma once
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct lfm_engine lfm_engine;

typedef struct {
  int prompt_tokens;
  int reused_tokens;  // of them, those the last prompt left in the caches
  int tokens;  // generated, the prefill's included
  double prefill_ms, decode_ms;
  int cycles, accepted;  // speculative decoding: verify cycles and the tokens they accepted
  double gpu_ms;         // speculative decoding: the cycles' GPU time
  double vision_ms;      // pictures: the vision tower's GPU time
} lfm_stats;

// A picture as lfm.py's picture() writes it: uint8 RGB [h][w][3], and the processor's grid hb x wb (multiples of 32).
// It takes the prompt's next (hb / 32) (wb / 32) <|image|> rows.
typedef struct {
  const unsigned char* rgb;
  int w, h, hb, wb;
} lfm_picture;

// MODEL and DRAFT (NULL: plain decoding) are lfm_convert's files. A prompt plus its generated tokens must fit
// ctx - 64; the prompt runs in chunks of up to max_prompt tokens. With a drafter the engine is sized for trees of up to nodes (1 .. 31) nodes.
// NULL on failure, with the reason in err.
lfm_engine* lfm_open(const char* model, const char* draft, int ctx, int max_prompt, int nodes, char* err, size_t err_len);

// The vision tower for an LFM3-VL model: VISION is lfm.py's file, METAL_DIR the folder with vision.metal. 0, or -1
// with the reason in err.
int lfm_open_vision(lfm_engine* e, const char* vision, const char* metal_dir, char* err, size_t err_len);

// Up to n tokens or eos (n = 0: only the prompt, which a later prompt that starts with it reuses). on_token gets each
// token as it is decoded, and -1 before each chunk of the prompt; it returns nonzero to stop the run. temp 0 and repeat_penalty 1 decode greedily.
// nodes: at most lfm_open's, and at most 15 when sampling. top_k: 1 .. 64. top_p: 1 keeps every token.
// pictures (n_pictures, in prompt order)
// need lfm_open_vision. 0, or -1 with the reason in err.
int lfm_generate(lfm_engine* e, const int* prompt, int n_prompt, const lfm_picture* pictures, int n_pictures, int n,
                 int eos, int nodes, float temp, int top_k, float top_p, unsigned seed, float repeat_penalty, int warmup,
                 int (*on_token)(int token, void* user), void* user, lfm_stats* stats, char* err, size_t err_len);

// Drops the cached prompt prefix (its conv states; the K / V caches stay allocated).
void lfm_forget(lfm_engine* e);

void lfm_close(lfm_engine* e);

// lfm_convert.mm: writes MODEL and DRAFT from the published GGUFs of LFM3-1.7B QAD Q4_0 and its DFlash2 drafter, as
// lfm.py does. DRAFT_VOCAB: the drafter's token ids (int32, sorted). cancelled (or NULL) is polled. 0, or -1 with the
// reason in err; nothing is left behind on failure.
int lfm_convert(const char* model_gguf, const char* draft_gguf, const char* draft_vocab, const char* model,
                const char* draft, int (*cancelled)(void* user), void* user, char* err, size_t err_len);

#ifdef __cplusplus
}
#endif
