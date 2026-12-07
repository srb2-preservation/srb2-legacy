#ifndef __IOS_DIALOG_H__
#define __IOS_DIALOG_H__

#include <SDL3/SDL.h>

// SDL_ShowOpenFileDialog isn't implemented on iOS.
void iOS_ShowOpenFileDialog(SDL_DialogFileCallback callback, void *userdata, SDL_Window *window, const char *defaultpath, bool allowmany);

// Whether a view, such as the file dialog, is open on top of the window.
bool iOS_WindowHasDialog(SDL_Window *window);

// Deletes the copies of the files picked the last time the game ran.
void iOS_DeletePickedFiles(void);

#endif
