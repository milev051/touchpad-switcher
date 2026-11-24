#import "ring_drag.h"

static uint32_t pathBit(int32_t path) {
    return path >= 0 && path < 32 ? (1u << path) : 0;
}

void RingDragTouchFrame(RingDragTouchState *state, BOOL buttonDown, BOOL gestureActive,
                        const int32_t *paths, int count, BOOL *counted) {
    uint32_t present = 0;
    for (int i = 0; i < count; i++) present |= pathBit(paths[i]);
    if (!buttonDown) {
        state->heldPaths = 0;
    } else if (!state->buttonWasDown) {
        state->heldPaths = gestureActive ? 0 : present;
    } else {
        state->heldPaths &= present;   // a lifted click finger is gone for good
    }
    state->buttonWasDown = buttonDown;
    for (int i = 0; i < count; i++) counted[i] = (state->heldPaths & pathBit(paths[i])) == 0;
}
