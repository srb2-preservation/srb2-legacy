#ifndef __MAC_DIALOG_H__
#define __MAC_DIALOG_H__

#include <stdbool.h>

// Whether a sheet, such as a file dialog, is open on this NSWindow.
bool OSX_WindowHasSheet(void *nswindow);

#endif
