#include "CodeProvider.h"
#include <CCryptoBoringSSL_curve25519.h>

_Static_assert(SPAKE2_MAX_MSG_SIZE == SPCodeMessageBytes, "Update protocol version for new message format");
_Static_assert(SPAKE2_MAX_KEY_SIZE == SPCodeResultBytes, "Unexpected output size");

SPCodeContext *sp_code_new(int phone, const uint8_t *mine, size_t mineCount,
                           const uint8_t *theirs, size_t theirCount) {
    return (SPCodeContext *)SPAKE2_CTX_new(phone ? spake2_role_alice : spake2_role_bob,
                                          mine, mineCount, theirs, theirCount);
}
void sp_code_free(SPCodeContext *context) { SPAKE2_CTX_free((SPAKE2_CTX *)context); }

int sp_code_start(SPCodeContext *context, uint8_t *message, size_t capacity,
                  const uint8_t *digits, size_t count) {
    size_t written = 0;
    return capacity == SPCodeMessageBytes && count == 8 &&
        SPAKE2_generate_msg((SPAKE2_CTX *)context, message, &written, capacity, digits, count) == 1 &&
        written == SPCodeMessageBytes;
}
int sp_code_finish(SPCodeContext *context, uint8_t *out, size_t capacity,
                   const uint8_t *message, size_t size) {
    size_t written = 0;
    return capacity == SPCodeResultBytes && size == SPCodeMessageBytes &&
        SPAKE2_process_msg((SPAKE2_CTX *)context, out, &written, capacity, message, size) == 1 &&
        written == SPCodeResultBytes;
}
