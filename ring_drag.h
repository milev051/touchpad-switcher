// Using the menu while a file is dragged. On a trackpad the finger that
// holds the click stays down next to the three gesture fingers, so it must
// not count as a fourth finger (four fingers cancel the menu).
#import <Cocoa/Cocoa.h>

typedef struct {
    uint32_t heldPaths;     // bit per touch path that held the click (path 0-31)
    BOOL buttonWasDown;
} RingDragTouchState;

// Call once per trackpad frame with the active touches' path indexes. When the
// left button goes down outside the menu, the touches on the trackpad at that
// moment are the click fingers; they are left out (counted[i] = NO) until
// they lift or the button is released. A click made while the menu is open
// (gestureActive) is not a drag and leaves every finger counted.
void RingDragTouchFrame(RingDragTouchState *state, BOOL buttonDown, BOOL gestureActive,
                        const int32_t *paths, int count, BOOL *counted);
