// SRB2 LEGACY
//-----------------------------------------------------------------------------
// Copyright (C) 2026 by SRB2 Preservation.
//
// This program is free software distributed under the
// terms of the GNU General Public License, version 2.
// See the 'LICENSE' file for more details.
//-----------------------------------------------------------------------------
/// \file  st_tastraj.c
/// \brief SRB2 TAS Build: trajectory preview
///
///        Predicts where the player will be on each of the next tics if no
///        more thrust is added: momentum, gravity, ground friction, landing
///        and wall collision, run on a private copy of the player's mobj.
///        Draws that path as a line with a dot per tic, and a cross where
///        the player would hit a wall.
///
///        Nothing here may change game state, or a TAS would desync: no
///        P_CheckPosition (it picks up rings and runs Lua hooks), no
///        P_GetMobjGravity (it writes eflags). The few globals the map
///        helpers set are saved and restored around the prediction.

#include <math.h>

#include "doomdef.h"
#include "doomstat.h"
#include "command.h"
#include "g_game.h"
#include "r_local.h"
#include "p_local.h"
#include "p_slopes.h"
#include "p_spec.h"
#include "v_video.h"
#include "i_video.h"
#include "st_stuff.h"
#include "st_tastraj.h"

#ifdef HWRENDER
#include "hardware/hw_main.h"
#endif

#define TASTRAJ_MAXTICS (5*TICRATE)

static CV_PossibleValue_t tastrajtics_cons_t[] = {{1, "MIN"}, {TASTRAJ_MAXTICS, "MAX"}, {0, NULL}};
consvar_t cv_tastrajectory = CVAR_INIT ("tas_trajectory", "On", NULL, CV_SAVE, CV_OnOff, NULL);
consvar_t cv_tastrajectorytics = CVAR_INIT ("tas_trajectorytics", "35", NULL, CV_SAVE, tastrajtics_cons_t, NULL);

// Palette indexes
#define TRAJ_LINECOLOR 103 // yellow
#define TRAJ_DOTCOLOR 0 // white
#define TRAJ_OUTLINECOLOR 31 // black
#define TRAJ_WALLCOLOR 125 // red

// ==========================================================================
//                                PREDICTION
// ==========================================================================

typedef struct
{
	fixed_t x, y, z;
} trajpoint_t;

static struct
{
	// what this prediction was made from
	tic_t gametic;
	mobj_t *mo;
	INT32 tics;

	// pts[0] is where the player is now, pts[i] where they are after i tics
	INT32 numpts;
	trajpoint_t pts[TASTRAJ_MAXTICS+1];

	// the point on the wall the player runs into, after the last point
	boolean hitwall;
	trajpoint_t wall;
} traj;

// Position check state
static mobj_t *ck_mo;
static fixed_t ck_bbox[4];
static fixed_t ck_floorz, ck_ceilingz;
static pslope_t *ck_floorslope;
static line_t *ck_blockline, *ck_floorline, *ck_ceilingline;

// PIT_CheckLine without the Lua hook
static boolean TASTraj_CheckLine(line_t *ld)
{
	if (ld->polyobj && !(ld->polyobj->flags & POF_SOLID))
		return true;

	if (ck_bbox[BOXRIGHT] <= ld->bbox[BOXLEFT] || ck_bbox[BOXLEFT] >= ld->bbox[BOXRIGHT]
	|| ck_bbox[BOXTOP] <= ld->bbox[BOXBOTTOM] || ck_bbox[BOXBOTTOM] >= ld->bbox[BOXTOP])
		return true;

	if (P_BoxOnLineSide(ck_bbox, ld) != -1)
		return true;

	if (!ld->backsector) // one sided line
	{
		if (P_PointOnLineSide(ck_mo->x, ck_mo->y, ld))
			return true; // don't hit the back side
		ck_blockline = ld;
		return false;
	}

	if (ld->flags & ML_IMPASSIBLE)
	{
		ck_blockline = ld;
		return false;
	}

	P_LineOpening(ld, ck_mo);

	if (opentop < ck_ceilingz)
	{
		ck_ceilingz = opentop;
		ck_ceilingline = ld;
	}

	if (openbottom > ck_floorz)
	{
		ck_floorz = openbottom;
		ck_floorslope = openbottomslope;
		ck_floorline = ld;
	}

	return true;
}

// P_CheckPosition for walls and floors only. Objects are not checked: they
// would be touched (rings picked up, springs used), and they can move.
static boolean TASTraj_CheckPosition(mobj_t *mo, fixed_t x, fixed_t y)
{
	sector_t *sec = R_PointInSubsector(x, y)->sector;
	INT32 xl, xh, yl, yh, bx, by;
	boolean ok = true;

	ck_mo = mo;
	tmx = x; // P_LineOpening reads these for slopes
	tmy = y;

	ck_bbox[BOXTOP] = y + mo->radius;
	ck_bbox[BOXBOTTOM] = y - mo->radius;
	ck_bbox[BOXRIGHT] = x + mo->radius;
	ck_bbox[BOXLEFT] = x - mo->radius;

	ck_blockline = ck_floorline = ck_ceilingline = NULL;
	ck_floorz = P_GetFloorZ(mo, sec, x, y, NULL);
	ck_ceilingz = P_GetCeilingZ(mo, sec, x, y, NULL);
	ck_floorslope = sec->f_slope;

	if (sec->ffloors)
	{
		ffloor_t *rover;
		const fixed_t thingtop = mo->z + mo->height;

		for (rover = sec->ffloors; rover; rover = rover->next)
		{
			fixed_t topheight, bottomheight, delta1, delta2;

			if (!(rover->flags & FF_EXISTS))
				continue;

			// goo pushes the player around in ways not modelled here
			if ((rover->flags & (FF_SWIMMABLE|FF_GOOWATER)) == (FF_SWIMMABLE|FF_GOOWATER))
				continue;

			if (P_CheckSolidLava(mo, rover) || P_CanRunOnWater(mo->player, rover))
				;
			else if (!(rover->flags & (FF_BLOCKPLAYER|FF_QUICKSAND)))
				continue;

			topheight = P_GetFOFTopZ(mo, sec, rover, x, y, NULL);
			bottomheight = P_GetFOFBottomZ(mo, sec, rover, x, y, NULL);

			if (rover->flags & FF_QUICKSAND)
			{
				if (mo->z < topheight && bottomheight < thingtop && ck_floorz < mo->z)
				{
					ck_floorz = mo->z;
					ck_floorslope = NULL;
				}
				continue;
			}

			delta1 = mo->z - (bottomheight + ((topheight - bottomheight)/2));
			delta2 = thingtop - (bottomheight + ((topheight - bottomheight)/2));

			if (topheight > ck_floorz && abs(delta1) < abs(delta2)
				&& !(rover->flags & FF_REVERSEPLATFORM))
			{
				ck_floorz = topheight;
				ck_floorslope = *rover->t_slope;
			}
			if (bottomheight < ck_ceilingz && abs(delta1) >= abs(delta2)
				&& !(rover->flags & FF_PLATFORM))
			{
				ck_ceilingz = bottomheight;
			}
		}
	}

	if (mo->flags & MF_NOCLIP)
		return true;

	xl = (unsigned)(ck_bbox[BOXLEFT] - bmaporgx - MAXRADIUS)>>MAPBLOCKSHIFT;
	xh = (unsigned)(ck_bbox[BOXRIGHT] - bmaporgx + MAXRADIUS)>>MAPBLOCKSHIFT;
	yl = (unsigned)(ck_bbox[BOXBOTTOM] - bmaporgy - MAXRADIUS)>>MAPBLOCKSHIFT;
	yh = (unsigned)(ck_bbox[BOXTOP] - bmaporgy + MAXRADIUS)>>MAPBLOCKSHIFT;

	BMBOUNDFIX(xl, xh, yl, yh);

	// validcount only marks what this pass has seen; the renderer bumps it
	// every frame too, so this doesn't affect the game.
	validcount++;

	for (bx = xl; bx <= xh; bx++)
		for (by = yl; by <= yh; by++)
			if (!P_BlockLinesIterator(bx, by, TASTraj_CheckLine))
				ok = false;

	return ok;
}

// One step of P_TryMove. On success, *newz is the height after stepping
// down. On failure, *hitline is the line that blocked, if one did.
static boolean TASTraj_TryStep(mobj_t *mo, fixed_t x, fixed_t y, fixed_t *newz, line_t **hitline)
{
	const boolean flip = (mo->eflags & MFE_VERTICALFLIP) != 0;
	fixed_t maxstep = FixedMul(MAXSTEPMOVE, mo->scale);
	fixed_t z = mo->z, thingtop = mo->z + mo->height;

	*hitline = NULL;
	*newz = z;

	if (!TASTraj_CheckPosition(mo, x, y))
	{
		*hitline = ck_blockline;
		return false;
	}

	if (mo->flags & MF_NOCLIP)
		return true;

	if (P_PlayerTouchingSectorSpecial(mo->player, 1, 13)
	|| GETSECSPECIAL(R_PointInSubsector(x, y)->sector->special, 1) == 13)
		maxstep <<= 1;

	if (mo->state == &states[S_PLAY_SPRING]
	&& P_MobjFlip(mo)*mo->momz > FixedMul(FRACUNIT, mo->scale))
		maxstep = 0;

	if (ck_ceilingz - ck_floorz < mo->height)
	{
		*hitline = ck_ceilingline ? ck_ceilingline : ck_floorline;
		return false; // doesn't fit
	}

	if (flip ? (mo->z < ck_floorz) : (ck_ceilingz < thingtop))
	{
		*hitline = flip ? ck_floorline : ck_ceilingline;
		return false; // would have to duck
	}

	// step down
	if (maxstep > 0 && !(P_PlayerTouchingSectorSpecial(mo->player, 1, 14)
		|| GETSECSPECIAL(R_PointInSubsector(x, y)->sector->special, 1) == 14))
	{
		if (flip)
		{
			if (thingtop == mo->ceilingz && ck_ceilingz > thingtop && ck_ceilingz - thingtop <= maxstep)
				thingtop = ck_ceilingz;
			z = thingtop - mo->height;
		}
		else if (z == mo->floorz && ck_floorz < z && z - ck_floorz <= maxstep)
			z = ck_floorz;
		else if (ck_floorslope && ck_floorz > z && ck_floorz - z <= maxstep)
			z = ck_floorz;
	}

	// step up
	if (flip ? (thingtop - ck_ceilingz > maxstep) : (ck_floorz - z > maxstep))
	{
		*hitline = flip ? ck_ceilingline : ck_floorline;
		return false; // too big a step up
	}

	*newz = z;
	return true;
}

// The point on the wall the player runs into from (x, y)
static void TASTraj_WallPoint(mobj_t *mo, fixed_t x, fixed_t y, line_t *ld, trajpoint_t *out)
{
	out->z = mo->z + mo->height/2;

	if (ld)
	{
		// closest point to the player's centre on the line segment
		const double x1 = FIXED_TO_FLOAT(ld->v1->x), y1 = FIXED_TO_FLOAT(ld->v1->y);
		const double dx = FIXED_TO_FLOAT(ld->dx), dy = FIXED_TO_FLOAT(ld->dy);
		const double len2 = dx*dx + dy*dy;
		double t = 0.0;

		if (len2 > 0.0)
			t = ((FIXED_TO_FLOAT(x) - x1)*dx + (FIXED_TO_FLOAT(y) - y1)*dy) / len2;
		if (t < 0.0)
			t = 0.0;
		else if (t > 1.0)
			t = 1.0;

		out->x = FLOAT_TO_FIXED(x1 + t*dx);
		out->y = FLOAT_TO_FIXED(y1 + t*dy);
	}
	else
	{
		// blocked by the floor or ceiling of the sector itself: the edge
		// of the player's box in the direction of travel
		const angle_t ang = R_PointToAngle2(0, 0, mo->momx, mo->momy);
		out->x = x + FixedMul(mo->radius, FINECOSINE(ang>>ANGLETOFINESHIFT));
		out->y = y + FixedMul(mo->radius, FINESINE(ang>>ANGLETOFINESHIFT));
	}
}

// P_TryMove: moves mo to (x, y) in radius-sized steps. If a wall is in the
// way, mo is left touching it, the wall point is stored and false returned.
static boolean TASTraj_TryMove(mobj_t *mo, fixed_t x, fixed_t y)
{
	fixed_t radius = mo->radius;
	fixed_t tryx = mo->x, tryy = mo->y;
	fixed_t lastx = mo->x, lasty = mo->y;
	fixed_t newz;
	line_t *hitline;

	if (radius < MAXRADIUS/2)
		radius = MAXRADIUS/2;

	do
	{
		if (mo->flags & MF_NOCLIP)
		{
			tryx = x;
			tryy = y;
		}
		else
		{
			if (x-tryx > radius)
				tryx += radius;
			else if (x-tryx < -radius)
				tryx -= radius;
			else
				tryx = x;
			if (y-tryy > radius)
				tryy += radius;
			else if (y-tryy < -radius)
				tryy -= radius;
			else
				tryy = y;
		}

		if (!TASTraj_TryStep(mo, tryx, tryy, &newz, &hitline))
		{
			// find where between the last good step and this one the
			// player touches the wall
			fixed_t goodx = lastx, goody = lasty, badx = tryx, bady = tryy;
			line_t *ld = hitline;
			INT32 i;

			for (i = 0; i < 12; i++)
			{
				const fixed_t midx = goodx + (badx - goodx)/2;
				const fixed_t midy = goody + (bady - goody)/2;
				fixed_t midz;
				line_t *midline;

				if (TASTraj_TryStep(mo, midx, midy, &midz, &midline))
				{
					goodx = midx;
					goody = midy;
				}
				else
				{
					badx = midx;
					bady = midy;
					if (midline)
						ld = midline;
				}
			}

			mo->x = goodx;
			mo->y = goody;
			traj.hitwall = true;
			TASTraj_WallPoint(mo, goodx, goody, ld, &traj.wall);
			return false;
		}

		// as in P_TryMove, x and y only change once the whole move is ok
		mo->z = newz;
		mo->floorz = ck_floorz;
		mo->ceilingz = ck_ceilingz;
		lastx = tryx;
		lasty = tryy;
	} while (tryx != x || tryy != y);

	mo->x = x;
	mo->y = y;
	return true;
}

// P_GetMobjGravity without writing to the mobj. The direction of gravity
// is taken to stay as it is now.
static fixed_t TASTraj_Gravity(mobj_t *mo)
{
	player_t *player = mo->player;
	sector_t *sec = R_PointInSubsector(mo->x, mo->y)->sector;
	fixed_t gravityadd = gravity;
	boolean goopgravity = false, fofgravity = false;

	if (sec->ffloors)
	{
		ffloor_t *rover;

		for (rover = sec->ffloors; rover; rover = rover->next)
		{
			if (!(rover->flags & FF_EXISTS) || !P_InsideANonSolidFFloor(mo, rover))
				continue;

			if ((rover->flags & (FF_SWIMMABLE|FF_GOOWATER)) == (FF_SWIMMABLE|FF_GOOWATER))
				goopgravity = true;

			if (!(rover->master->frontsector->gravity))
				continue;

			gravityadd = FixedMul(gravity, FixedDiv(*rover->master->frontsector->gravity>>FRACBITS, 1000));
			fofgravity = true;
			break;
		}
	}

	if (!fofgravity && sec->gravity)
		gravityadd = FixedMul(gravity, FixedDiv(*sec->gravity>>FRACBITS, 1000));

	gravityadd = abs(gravityadd);

	if (mo->eflags & MFE_UNDERWATER && !goopgravity)
		gravityadd /= 3;

	if ((player->pflags & PF_GLIDING)
	|| (player->charability == CA_FLY && (player->powers[pw_tailsfly]
		|| (mo->state >= &states[S_PLAY_SPC1] && mo->state <= &states[S_PLAY_SPC4]))))
		gravityadd /= 3;

	gravityadd = -P_MobjFlip(mo) * gravityadd;

	if (goopgravity)
		gravityadd = -gravityadd/5;

	return FixedMul(gravityadd, mo->scale);
}

static boolean TASTraj_OnGround(mobj_t *mo)
{
	if (mo->eflags & MFE_VERTICALFLIP)
		return mo->z + mo->height >= mo->ceilingz;
	return mo->z <= mo->floorz;
}

// Can the path be predicted from this state at all?
static boolean TASTraj_CanPredict(player_t *player)
{
	mobj_t *mo = player->mo;

	if (!mo || P_MobjWasRemoved(mo) || player->playerstate != PST_LIVE || player->spectator)
		return false;

	if (player->pflags & (PF_NIGHTSMODE|PF_MACESPIN|PF_CARRIED|PF_ITEMHANG|PF_ROPEHANG))
		return false;

	if (player->climbing)
		return false;

	if (mo->tracer && mo->tracer->type == MT_TUBEWAYPOINT)
		return false;

	return true;
}

static void TASTraj_AddPoint(mobj_t *mo)
{
	trajpoint_t *pt = &traj.pts[traj.numpts++];
	pt->x = mo->x;
	pt->y = mo->y;
	pt->z = mo->z;
}

// P_PlayerMobjThinker's movement, tic after tic, on a copy of the mobj
static void TASTraj_Predict(player_t *player, INT32 tics)
{
	const fixed_t savetmx = tmx, savetmy = tmy;
	const fixed_t saveopentop = opentop, saveopenbottom = openbottom, saveopenrange = openrange;
	const fixed_t savelowfloor = lowfloor, savehighceiling = highceiling;
	pslope_t *const saveopentopslope = opentopslope, *const saveopenbottomslope = openbottomslope;

	const fixed_t stopspeed = FixedMul(FRACUNIT, player->mo->scale);
	const boolean nocliph = (player->mo->flags & MF_NOCLIPHEIGHT) != 0;
	mobj_t sim;
	INT32 tic;
	UINT8 jumping = player->jumping;

	M_Memcpy(&sim, player->mo, sizeof sim);

	traj.numpts = 0;
	traj.hitwall = false;
	TASTraj_AddPoint(&sim);

	for (tic = 0; tic < tics; tic++)
	{
		const fixed_t oldx = sim.x, oldy = sim.y;
		const boolean flip = (sim.eflags & MFE_VERTICALFLIP) != 0;
		boolean onground;

		// P_DoJumpStuff: letting go of jump on the way up cuts the jump
		if (!(player->cmd.buttons & BT_JUMP) && (player->pflags & PF_JUMPED)
			&& P_MobjFlip(&sim)*sim.momz > 0 && jumping == 1)
		{
			sim.momz >>= 1;
			jumping = 0;
		}

		// P_XYMovement
		if (!TASTraj_TryMove(&sim, sim.x + sim.momx, sim.y + sim.momy))
		{
			TASTraj_AddPoint(&sim);
			break; // the game slides along the wall from here
		}

		// P_XYFriction, with the buttons held now staying held
		onground = TASTraj_OnGround(&sim);
		if (!nocliph && !player->homing && (onground || (player->pflags & PF_SLIDING)))
		{
			const fixed_t rmomx = sim.momx - player->cmomx, rmomy = sim.momy - player->cmomy;

			if ((player->pflags & PF_SPINNING) && (rmomx || rmomy) && !(player->pflags & PF_STARTDASH))
			{
				const fixed_t ns = FixedDiv(549*ORIG_FRICTION, 500*FRACUNIT);
				sim.momx = FixedMul(sim.momx, ns);
				sim.momy = FixedMul(sim.momy, ns);
			}
			else if (abs(rmomx) < stopspeed && abs(rmomy) < stopspeed
				&& (!(player->cmd.forwardmove && !(twodlevel || sim.flags2 & MF2_TWOD)) && !player->cmd.sidemove && !(player->pflags & PF_SPINNING))
				&& !(sim.standingslope && !(sim.standingslope->flags & SL_NOPHYSICS) && abs(sim.standingslope->zdelta) >= FRACUNIT/2))
			{
				sim.momx = player->cmomx;
				sim.momy = player->cmomy;
			}
			else
			{
				const fixed_t friction = (oldx == sim.x && oldy == sim.y) ? ORIG_FRICTION : sim.friction;
				sim.momx = FixedMul(sim.momx, friction);
				sim.momy = FixedMul(sim.momy, friction);
			}
		}

		// P_PlayerZMovement
		if (!onground || sim.momz
			|| (flip ? (sim.z + sim.height != sim.ceilingz) : (sim.z != sim.floorz)))
		{
			sim.z += sim.momz;

			if (!nocliph && TASTraj_OnGround(&sim))
			{
				sim.z = flip ? sim.ceilingz - sim.height : sim.floorz;

				if (P_MobjFlip(&sim)*sim.momz < 0) // landed
				{
					// cut momentum in half when landing with no controls held
					if (!(player->cmd.forwardmove || player->cmd.sidemove)
						&& !player->cmomx && !player->cmomy && !(player->pflags & PF_SPINNING))
					{
						sim.momx /= 2;
						sim.momy /= 2;
					}
				}
				sim.momz = 0;
			}
			else if (!(sim.flags & MF_NOGRAVITY))
			{
				fixed_t gravityadd = TASTraj_Gravity(&sim);
				if (!sim.momz)
					gravityadd <<= 1;
				sim.momz += gravityadd;
			}

			// hit the ceiling
			if (!nocliph && (flip ? (sim.z < sim.floorz) : (sim.z + sim.height > sim.ceilingz)))
			{
				sim.z = flip ? sim.floorz : sim.ceilingz - sim.height;
				if (P_MobjFlip(&sim)*sim.momz > 0)
					sim.momz = 0;
			}
		}

		TASTraj_AddPoint(&sim);
	}

	tmx = savetmx;
	tmy = savetmy;
	opentop = saveopentop;
	openbottom = saveopenbottom;
	openrange = saveopenrange;
	lowfloor = savelowfloor;
	highceiling = savehighceiling;
	opentopslope = saveopentopslope;
	openbottomslope = saveopenbottomslope;
}

// ==========================================================================
//                                 DRAWING
// ==========================================================================

// The main view as last set up for rendering, in screen pixels
static struct
{
	boolean valid;
	player_t *player;
	double x, y, z;
	double cosa, sina; // yaw
	double cosp, sinp; // pitch, where the view is rotated rather than sheared
	double cx, cy; // where straight ahead lands on the screen
	double scale; // pixels per map unit at a distance of one unit
	double left, top, right, bottom;
	boolean flip; // upside down after rendering
} tasview;

void ST_TASTrajSaveView(player_t *player)
{
	const double toradians = 2.0*M_PI/4294967296.0;
	double pitch = 0.0;

	tasview.valid = false;
	if (splitscreen || player != &players[displayplayer])
		return;

	tasview.player = player;
	tasview.x = FIXED_TO_FLOAT(viewx);
	tasview.y = FIXED_TO_FLOAT(viewy);
	tasview.z = FIXED_TO_FLOAT(viewz);
	tasview.cosa = cos((double)viewangle * toradians);
	tasview.sina = sin((double)viewangle * toradians);
	tasview.flip = (postimgtype == postimg_flip);

#ifdef HWRENDER
	if (rendermode == render_opengl)
	{
		// HWR_SetTransformAiming and GLPerspective, for one full-screen view
		const double cotangent = 1.0/tan(HWR_GetPlayerFov(player)*M_PI/360.0);
		const double w = vid.width, h = vid.height;

		tasview.left = tasview.top = 0;
		tasview.right = w;
		tasview.bottom = h;
		tasview.cx = w/2;
		tasview.cy = h/2;
		tasview.scale = cotangent * w/2;

		if (cv_glshearing.value == 1 || (cv_glshearing.value == 2 && R_IsViewpointThirdPerson(player, false)))
		{
			const double viewaiming = FIXED_TO_FLOAT(AIMINGTODY(aimingangle)) * (w/h) / ((double)BASEVIDWIDTH/BASEVIDHEIGHT);
			tasview.cy += viewaiming * h / BASEVIDHEIGHT;
		}
		else
			pitch = (double)(INT32)aimingangle * toradians;
	}
	else
#endif
	{
		// R_ProjectSprite; R_SetupFreelook has put the aiming in centeryfrac
		tasview.left = viewwindowx;
		tasview.top = viewwindowy;
		tasview.right = viewwindowx + viewwidth;
		tasview.bottom = viewwindowy + viewheight;
		tasview.cx = viewwindowx + FIXED_TO_FLOAT(centerxfrac);
		tasview.cy = viewwindowy + FIXED_TO_FLOAT(centeryfrac);
		tasview.scale = FIXED_TO_FLOAT(projection);
	}

	tasview.cosp = cos(pitch);
	tasview.sinp = sin(pitch);
	tasview.valid = true;
}

typedef struct
{
	double f, r, u; // forward, right, up from the view
} campoint_t;

#define TRAJ_NEAR 4.0

static void TASTraj_ToCamera(const trajpoint_t *pt, campoint_t *out)
{
	const double dx = FIXED_TO_FLOAT(pt->x) - tasview.x;
	const double dy = FIXED_TO_FLOAT(pt->y) - tasview.y;
	const double dz = FIXED_TO_FLOAT(pt->z) - tasview.z;
	const double f = dx*tasview.cosa + dy*tasview.sina;

	out->r = dx*tasview.sina - dy*tasview.cosa;
	out->f = f*tasview.cosp + dz*tasview.sinp;
	out->u = dz*tasview.cosp - f*tasview.sinp;
}

// Only for points at least TRAJ_NEAR in front of the view
static void TASTraj_ToScreen(const campoint_t *c, double *sx, double *sy)
{
	*sx = tasview.cx + c->r * tasview.scale / c->f;
	*sy = tasview.cy - c->u * tasview.scale / c->f;
	if (tasview.flip)
		*sy = tasview.top + tasview.bottom - *sy;
}

static void TASTraj_Fill(double x, double y, INT32 size, INT32 color)
{
	V_DrawFill((INT32)floor(x) - size/2, (INT32)floor(y) - size/2, size, size, color|V_NOSCALESTART);
}

// A line on the screen, clipped to the view (Liang-Barsky)
static void TASTraj_Line2D(double x0, double y0, double x1, double y1, INT32 thick, INT32 color)
{
	const double dx = x1 - x0, dy = y1 - y0;
	const double p[4] = {-dx, dx, -dy, dy};
	const double q[4] = {x0 - tasview.left, tasview.right - 1 - x0, y0 - tasview.top, tasview.bottom - 1 - y0};
	double t0 = 0.0, t1 = 1.0, len;
	INT32 i, steps;

	for (i = 0; i < 4; i++)
	{
		if (p[i] == 0.0)
		{
			if (q[i] < 0.0)
				return;
		}
		else
		{
			const double t = q[i] / p[i];
			if (p[i] < 0.0)
			{
				if (t > t1)
					return;
				if (t > t0)
					t0 = t;
			}
			else
			{
				if (t < t0)
					return;
				if (t < t1)
					t1 = t;
			}
		}
	}

	x1 = x0 + t1*dx;
	y1 = y0 + t1*dy;
	x0 += t0*dx;
	y0 += t0*dy;

	len = fmax(fabs(x1 - x0), fabs(y1 - y0));
	steps = (INT32)(len / thick) + 1;
	for (i = 0; i <= steps; i++)
	{
		const double t = (double)i / steps;
		TASTraj_Fill(x0 + t*(x1 - x0), y0 + t*(y1 - y0), thick, color);
	}
}

// A line in the map, clipped to the near plane
static void TASTraj_Line3D(const trajpoint_t *a, const trajpoint_t *b, INT32 thick, INT32 color)
{
	campoint_t ca, cb;
	double x0, y0, x1, y1;

	TASTraj_ToCamera(a, &ca);
	TASTraj_ToCamera(b, &cb);

	if (ca.f < TRAJ_NEAR && cb.f < TRAJ_NEAR)
		return;

	if (ca.f < TRAJ_NEAR || cb.f < TRAJ_NEAR)
	{
		campoint_t *behind = (ca.f < TRAJ_NEAR) ? &ca : &cb;
		const campoint_t *front = (ca.f < TRAJ_NEAR) ? &cb : &ca;
		const double t = (TRAJ_NEAR - behind->f) / (front->f - behind->f);
		behind->r += t*(front->r - behind->r);
		behind->u += t*(front->u - behind->u);
		behind->f = TRAJ_NEAR;
	}

	TASTraj_ToScreen(&ca, &x0, &y0);
	TASTraj_ToScreen(&cb, &x1, &y1);
	TASTraj_Line2D(x0, y0, x1, y1, thick, color);
}

static boolean TASTraj_Project(const trajpoint_t *pt, double *sx, double *sy)
{
	campoint_t c;

	TASTraj_ToCamera(pt, &c);
	if (c.f < TRAJ_NEAR)
		return false;

	TASTraj_ToScreen(&c, sx, sy);
	return *sx >= tasview.left && *sx < tasview.right && *sy >= tasview.top && *sy < tasview.bottom;
}

void ST_DrawTASTrajectory(void)
{
	player_t *player = stplyr;
	const INT32 thick = max(1, vid.dupx/2);
	const INT32 dot = 2*thick + 1;
	INT32 i;

	if (!tasview.valid)
		return;
	tasview.valid = false; // don't draw into a view that wasn't rendered

	if (!cv_tastrajectory.value || gamestate != GS_LEVEL || tasview.player != player
		|| !TASTraj_CanPredict(player))
		return;

	if (traj.gametic != gametic || traj.mo != player->mo || traj.tics != cv_tastrajectorytics.value)
	{
		TASTraj_Predict(player, cv_tastrajectorytics.value);
		traj.gametic = gametic;
		traj.mo = player->mo;
		traj.tics = cv_tastrajectorytics.value;
	}

	// Mark the middle of the player rather than their feet
	for (i = 0; i < traj.numpts; i++)
		traj.pts[i].z += player->mo->height/2;

	for (i = 1; i < traj.numpts; i++)
		TASTraj_Line3D(&traj.pts[i-1], &traj.pts[i], thick, TRAJ_LINECOLOR);

	if (traj.hitwall && traj.numpts > 0)
		TASTraj_Line3D(&traj.pts[traj.numpts-1], &traj.wall, thick, TRAJ_WALLCOLOR);

	for (i = 1; i < traj.numpts; i++)
	{
		double sx, sy;
		if (!TASTraj_Project(&traj.pts[i], &sx, &sy))
			continue;
		TASTraj_Fill(sx, sy, dot + 2*thick, TRAJ_OUTLINECOLOR);
		TASTraj_Fill(sx, sy, dot, TRAJ_DOTCOLOR);
	}

	if (traj.hitwall)
	{
		double sx, sy;
		if (TASTraj_Project(&traj.wall, &sx, &sy))
		{
			const double arm = 3*dot;
			TASTraj_Line2D(sx - arm, sy - arm, sx + arm, sy + arm, thick + 2, TRAJ_OUTLINECOLOR);
			TASTraj_Line2D(sx - arm, sy + arm, sx + arm, sy - arm, thick + 2, TRAJ_OUTLINECOLOR);
			TASTraj_Line2D(sx - arm, sy - arm, sx + arm, sy + arm, thick, TRAJ_WALLCOLOR);
			TASTraj_Line2D(sx - arm, sy + arm, sx + arm, sy - arm, thick, TRAJ_WALLCOLOR);
		}
	}

	for (i = 0; i < traj.numpts; i++)
		traj.pts[i].z -= player->mo->height/2;
}
