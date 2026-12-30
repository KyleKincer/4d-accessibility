// Drawing by the host application's own image, which is what the bridge observes.
#include <CoreText/CoreText.h>
CTLineRef AXBTestHostLine(CFAttributedStringRef text) { return CTLineCreateWithAttributedString(text); }
