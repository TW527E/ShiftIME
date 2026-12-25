#include "LoginBridge.h"
bool ShiftAddLoginItem(LSSharedFileListRef list, CFURLRef app) {
    // kLSSharedFileListItemLast is a sentinel, never retain it as a Swift object.
    LSSharedFileListItemRef item = LSSharedFileListInsertItemURL(
        list, kLSSharedFileListItemLast, NULL, NULL, app, NULL, NULL);
    if (!item) return false;
    CFRelease(item);
    return true;
}
