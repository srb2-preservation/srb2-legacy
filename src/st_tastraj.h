// SRB2 LEGACY
//-----------------------------------------------------------------------------
// Copyright (C) 2026 by SRB2 Preservation.
//
// This program is free software distributed under the
// terms of the GNU General Public License, version 2.
// See the 'LICENSE' file for more details.
//-----------------------------------------------------------------------------
/// \file  st_tastraj.h
/// \brief SRB2 TAS Build: trajectory preview

#ifndef __ST_TASTRAJ__
#define __ST_TASTRAJ__

#include "command.h"

struct player_s;

extern consvar_t cv_tastrajectory, cv_tastrajectorytics;

// Called by both renderers right after the main view is set up, before
// skyboxes or portals can move it, so the HUD can project into that view.
void ST_TASTrajSaveView(struct player_s *player);

// Draws the predicted path of stplyr. Reads game state, never changes it.
void ST_DrawTASTrajectory(void);

#endif
