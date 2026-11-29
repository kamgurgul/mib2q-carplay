package com.luka.carplay.rgd;

import com.luka.carplay.core.CarPlayApp;

/**
 * One resolved instruction shared by HUD and renderer. Raw route data stays untouched; RouteGuidance/BAP session
 * ownership decides whether guidance is active.
 */
final class ManeuverPresentation {
    static final ManeuverPresentation NONE =
            new ManeuverPresentation(-1, ManeuverMapper.NO_SYMBOL, ManeuverMapper.DIR_STRAIGHT);
    static final ManeuverPresentation FOLLOW =
            new ManeuverPresentation(-1, ManeuverMapper.FOLLOW_STREET, ManeuverMapper.DIR_STRAIGHT);

    final int slot;
    final int main;
    final int direction;
    final ManeuverSemantics semantics;
    final RoundaboutSchematic schematic;

    private ManeuverPresentation(int slot, int main, int direction) {
        this(slot, main, direction, null, null);
    }

    private ManeuverPresentation(
            int slot, int main, int direction, ManeuverSemantics semantics, RoundaboutSchematic schematic) {
        this.slot = slot;
        this.main = main;
        this.direction = direction;
        this.semantics = semantics;
        this.schematic = schematic;
    }

    boolean hasManeuver() {
        return slot >= 0;
    }

    /* VC route-text marker before the next road. The VC font table has the plain
     * arrows U+2190..U+2199 but no hooked or U-turn ones. */
    static final char NO_ARROW = '\u25CF'; // filled circle

    /**
     * Arrow for an ordinary turn, lane change or U-turn; the circle for anything whose side is not a reliable
     * instruction (roundabouts, arrival, follow road).
     */
    char textMarker() {
        if (!hasManeuver()) return NO_ARROW;
        if (main == ManeuverMapper.UTURN) return '\u2193';
        if (main != ManeuverMapper.TURN && main != ManeuverMapper.CHANGE_LANE) return NO_ARROW;
        // Entering a roundabout maps to TURN by driving side alone.
        if (semantics.mappingType() == ManeuverMapper.MT_ENTER_ROUNDABOUT) return NO_ARROW;
        boolean lane = main == ManeuverMapper.CHANGE_LANE;
        switch (direction) {
            case ManeuverMapper.DIR_STRAIGHT:
                return '\u2191';
            case ManeuverMapper.DIR_SLIGHT_LEFT:
                return '\u2196';
            case ManeuverMapper.DIR_LEFT:
                return lane ? '\u2196' : '\u2190';
            case ManeuverMapper.DIR_SHARP_LEFT:
                return '\u2199';
            case ManeuverMapper.DIR_UTURN:
                return '\u2193';
            case ManeuverMapper.DIR_SHARP_RIGHT:
                return '\u2198';
            case ManeuverMapper.DIR_RIGHT:
                return lane ? '\u2197' : '\u2192';
            case ManeuverMapper.DIR_SLIGHT_RIGHT:
                return '\u2197';
            default:
                return NO_ARROW;
        }
    }

    static int currentSlot(RouteGuidance.State s) {
        if (s.maneuverOrder == null || s.maneuverOrder.length == 0) return -1;
        int slot = s.maneuverOrder[0];
        return slot >= 0 && slot < s.mType.length ? slot : -1;
    }

    static int vehicleDrivingSide() {
        try {
            return CarPlayApp.isVehicleRightHandDrive()
                    ? ManeuverMapper.DRIVING_SIDE_LEFT
                    : ManeuverMapper.DRIVING_SIDE_RIGHT;
        } catch (NoClassDefFoundError e) {
            return ManeuverMapper.DRIVING_SIDE_RIGHT;
        }
    }

    static ManeuverPresentation resolve(RouteGuidance.State s, boolean active) {
        return resolve(s, active, vehicleDrivingSide());
    }

    static ManeuverPresentation resolve(RouteGuidance.State s, boolean active, int fallbackDrivingSide) {
        if (!active) return NONE;
        // Only the current list entry is authoritative. Count is a total, not
        // availability; a missing/unknown current entry must never borrow look-ahead.
        int slot = currentSlot(s);
        if (slot < 0 || !ManeuverMapper.isValidType(s.mType[slot])) return FOLLOW;
        NavigationStack stack = NavigationStack.forSource(s.sourceName);
        ManeuverSemantics semantics =
                stack.resolve(
                        s.mType[slot],
                        s.mJunctionType[slot],
                        s.mDrivingSide[slot],
                        fallbackDrivingSide,
                        s.mTurnAngle[slot],
                        anglePresent(s, slot));
        int[] mapped =
                ManeuverMapper.map(
                        semantics.mappingType(),
                        semantics.angle,
                        semantics.junctionType,
                        semantics.drivingSide,
                        semantics.anglePresent);
        if (mapped[0] == ManeuverMapper.NO_INFO || mapped[0] == ManeuverMapper.NO_SYMBOL) return FOLLOW;
        RoundaboutSchematic schematic =
                stack == NavigationStack.YANDEX ? RoundaboutSchematic.create(semantics, s.mJunctionAngles[slot]) : null;
        return new ManeuverPresentation(
                slot, mapped[0], schematic == null ? mapped[1] : schematic.direction, semantics, schematic);
    }

    static boolean anglePresent(RouteGuidance.State s, int slot) {
        return (s.mTurnAnglePresent != null && slot < s.mTurnAnglePresent.length && s.mTurnAnglePresent[slot])
                || s.mTurnAngle[slot] != -1;
    }
}
