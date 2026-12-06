#include "mac_dialog.h"

#include <objc/message.h>

bool OSX_WindowHasSheet(void *nswindow)
{
	if (!nswindow)
		return false;

	return ((id (*)(id, SEL))objc_msgSend)((id)nswindow, sel_registerName("attachedSheet")) != NULL;
}
