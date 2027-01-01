#pragma once
#include <stddef.h>
#include <stdint.h>

// Narrow Swift bridge for the prefixed CCryptoBoringSSL public API.
typedef struct SPCodeContext SPCodeContext;
enum { SPCodeMessageBytes = 32, SPCodeResultBytes = 64 };
SPCodeContext *sp_code_new(int phone, const uint8_t *mine, size_t mineCount,
                           const uint8_t *theirs, size_t theirCount);
void sp_code_free(SPCodeContext *context);
int sp_code_start(SPCodeContext *context, uint8_t *message, size_t capacity,
                  const uint8_t *digits, size_t count);
int sp_code_finish(SPCodeContext *context, uint8_t *out, size_t capacity,
                   const uint8_t *message, size_t size);
