// SONIC ROBO BLAST 2
//-----------------------------------------------------------------------------
// Copyright (C) 1993-1996 by id Software, Inc.
// Copyright (C) 1998-2000 by DooM Legacy Team.
// Copyright (C) 1999-2018 by Sonic Team Junior.
//
// This program is free software distributed under the
// terms of the GNU General Public License, version 2.
// See the 'LICENSE' file for more details.
//-----------------------------------------------------------------------------
/// \file  i_system.h
/// \brief System specific interface stuff.

#ifndef __I_SYSTEM__
#define __I_SYSTEM__

#include "d_ticcmd.h"
#include "d_event.h"

#ifdef __EMSCRIPTEN__
#include <emscripten.h>
#endif

#ifdef __GNUG__
#pragma interface
#endif

/**	\brief max quit functions
*/
#define MAX_QUIT_FUNCS     16


/**	\brief Graphic system had started up
*/
extern UINT8 graphics_started;

/**	\brief Keyboard system is up and run
*/
extern UINT8 keyboard_started;

/**	\brief	The I_GetFreeMem function

	\param	total	total memory in the system

	\return	free memory in the system
*/
size_t I_GetFreeMem(size_t *total);


/**	\brief	Returns precise time value for performance measurement. The precise
            time should be a monotonically increasing counter, and will wrap.
			precise_t is internally represented as an unsigned integer and
			integer arithmetic may be used directly between values of precise_t.
*/
precise_t I_GetPreciseTime(void);

/**	\brief	Fills a buffer with random data, returns amount of data obtained.
  */
size_t I_GetRandomBytes(char *destination, size_t count);

/** \brief  Get the precision of precise_t in units per second. Invocations of
            this function for the program's duration MUST return the same value.
  */
UINT64 I_GetPrecisePrecision(void);


/**	\brief	Returns the difference between precise times as microseconds.
  */
int I_PreciseToMicros(precise_t);

/** \brief  Get the current time in rendering tics, including fractions.
*/
double I_GetFrameTime(void);


/**	\brief	Sleeps for the given duration in milliseconds. Depending on the
            operating system's scheduler, the calling thread may give up its
			time slice for a longer duration. The implementation should give a
			best effort to sleep for the given duration, without spin-locking.
			Calling code should check the current precise time after sleeping
			and not assume the thread has slept for the expected duration.
*/
void I_Sleep(UINT32 ms);


/**	\brief Get events

	Called by D_SRB2Loop,
	called before processing each tic in a frame.
	Quick syncronous operations are performed here.
	Can call D_PostEvent.
*/
void I_GetEvent(void);

/**	\brief Asynchronous interrupt functions should maintain private queues
	that are read by the synchronous functions
	to be converted into events.
*/
void I_OsPolling(void);

// Either returns a null ticcmd,
// or calls a loadable driver to build it.
// This ticcmd will then be modified by the gameloop
// for normal input.

/**	\brief Input for the first player
*/
ticcmd_t *I_BaseTiccmd(void);

/**	\brief Input for the sencond player
*/
ticcmd_t *I_BaseTiccmd2(void);

/**	\brief Called by M_Responder when quit is selected, return exit code 0
*/
void I_Quit(void) FUNCNORETURN;

#ifndef NOMUMBLE
#include "p_mobj.h" // mobj_t
#include "s_sound.h" // listener_t
/** \brief to update Mumble of Player Postion
*/
void I_UpdateMumble(const mobj_t *mobj, const listener_t listener);
#endif

/**	\brief Startup the first mouse
*/
void I_StartupMouse(void);

/**	\brief Startup the second mouse
*/
void I_StartupMouse2(void);

/**	\brief  setup timer irq and user timer routine.
*/
void I_StartupTimer(void);

/**	\brief sample quit function
*/
typedef void (*quitfuncptr)();

/**	\brief	add a list of functions to call at program cleanup

	\param	(*func)()	funcction to call at program cleanup

	\return	void
*/
void I_AddExitFunc(void (*func)());

/**	\brief	The I_RemoveExitFunc function

	\param	(*func)()	function to remove from the list

	\return	void
*/
void I_RemoveExitFunc(void (*func)());

/**	\brief Setup signal handler, plus stuff for trapping errors and cleanly exit.
*/
INT32 I_StartupSystem(void);

/**	\brief Shutdown systems
*/
void I_ShutdownSystem(void);

/**	\brief	The I_GetDiskFreeSpace function

	\param	freespace	a INT64 pointer to hold the free space amount

	\return	void
*/
void I_GetDiskFreeSpace(INT64 *freespace);

/**	\brief find out the user's name
*/
char *I_GetUserName(void);

/**	\brief	The I_mkdir function

	\param	dirname	string of mkidr
	\param	unixright	unix right

	\return status of new folder
*/
INT32 I_mkdir(const char *dirname, INT32 unixright);

/**	\brief Returns the path for SRB2's home folder
*/
const char *I_ConfigDir(void);

/**	\brief Find main WAD
		\return path to main WAD
*/
const char *I_LocateWad(void);

#if defined(__ANDROID__)
/**	\brief Location of the application's storage.
		\return path to app-specific files
*/
const char *I_AppStorageLocation(void);

/**	\brief Location that is considered the home.
		\return path to shareable media files
*/
const char *I_SharedStorageLocation(void);

/**	\brief Location that is removable storage.
		\return path to removable storage
*/
const char *I_RemovableStorageLocation(void);
#endif

/**	\brief Mouses events
*/
void I_GetMouseEvents(void);

/**	\brief Checks if the mouse needs to be grabbed
*/
void I_UpdateMouseGrab(void);

/** \brief Sets text input mode. When enabled, keyboard inputs will respect dead keys.
 */
void I_SetTextInputMode(boolean active);

/** \brief Retrieves current text input mode.
 */
boolean I_GetTextInputMode(void);

char *I_GetEnv(const char *name);

INT32 I_PutEnv(char *variable);

#if defined(__ANDROID__)
/**	\brief Checks if the app has been granted a specific permission.
		\return 1 if the permission was granted, 0 if not.
*/
INT32 I_CheckSystemPermission(const char *permission);

/**	\brief Asks the system for a specific permission.
		\return 1 if the permission was granted, 0 if not.
*/
INT32 I_RequestSystemPermission(const char *permission);

/**	\brief Checks if storage permission was granted.
		\return 1 if it was, 0 if not.
*/
INT32 I_StoragePermission(void);

/**	\brief Checks if the app has storage permission (different from granted.)
		\return 1 if it was, 0 if not.
*/
INT32 I_SystemStoragePermission(void);
#endif

/** \brief Open a native file picker for choosing an addon file.
	The dialog is asynchronous; poll for the result with I_PollAddonFilePicker.
	\param defaultpath Directory the dialog should start in, or NULL.
*/
void I_OpenAddonFilePicker(const char *defaultpath);

/** \brief Retrieve the path chosen in the addon file picker.
	\return The chosen path (valid until the next call), or NULL if nothing new was picked.
*/
const char *I_PollAddonFilePicker(void);

/** \brief Give time to a native dialog that needs the main thread to stay responsive.
	\return true if a dialog is open, and the frame shouldn't be drawn.
*/
boolean I_RunNativeDialog(void);

/** \brief Put data in system clipboard
*/
INT32 I_ClipboardCopy(const char *data, size_t size);

/** \brief Retrieve data from system clipboard
*/
const char *I_ClipboardPaste(void);

void I_RegisterSysCommands(void);

void I_CursedWindowMovement(int xd, int yd);

/** \brief Get the current platform
*/
const char *I_GetPlatform(void);

/** \brief Mount IndexedDB filesystem for WASM on program start, does nothing elsewhere
*/
FUNCINLINE static ATTRINLINE void I_MountIDBFS(void)
{
#ifdef __EMSCRIPTEN__
	EM_ASM(
		try
		{
			if (!FS.analyzePath('/home').exists) FS.mkdir('/home');
			if (!FS.analyzePath('/home/web_user').exists) FS.mkdir('/home/web_user');
			FS.mount(IDBFS, {}, '/home/web_user'); // Emscripten home directory
			FS.syncfs(true, function (err) {
			console.log(err);
			Module.ccall("main_program", 'number', [], [], {async: true});
        	});
		}
		catch (err)
		{
			console.log(err);
			Module.ccall("main_program", 'number', [], [], {async: true});
		}
    	);
#endif
}

/** \brief Sync IndexedDB filesystem with in memory fileystem for WASM, does nothing elsewhere
 * \todo use autoPersist in FS.mount
*/
FUNCINLINE static ATTRINLINE void I_SyncIDBFS(void)
{
#ifdef __EMSCRIPTEN__
	EM_ASM(
		FS.syncfs(function (err) {
		console.log(err); }
	);
	);
#endif
}

/** \brief Open A URL
*/
int I_OpenURL(const char *url);

#endif
