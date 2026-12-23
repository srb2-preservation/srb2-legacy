// SRB2 LEGACY
//-----------------------------------------------------------------------------
// Copyright (C) 2026 by SRB2 Preservation.
//
// This program is free software distributed under the
// terms of the GNU General Public License, version 2.
// See the 'LICENSE' file for more details.
//-----------------------------------------------------------------------------
/// \file  mac_touchbar.h
/// \brief Touch Bar support

#ifndef __MAC_TOUCHBAR_H__
#define __MAC_TOUCHBAR_H__

#ifdef HAVE_TOUCHBAR

#include "../../command.h"

extern consvar_t cv_touchbar;

// Registers cv_touchbar, which does the rest.
void OSX_InitTouchBar(void);

// Whether score/time/rings and lives are on the Touch Bar, and so shouldn't be drawn.
boolean OSX_TouchBarShowsHUD(void);

// The same for the score and time of the intermission, which are given here as they change.
boolean OSX_TouchBarShowsTally(UINT32 score, tic_t tics);

#else
#define OSX_TouchBarShowsHUD() false
#define OSX_TouchBarShowsTally(score, tics) false
#endif

#endif
