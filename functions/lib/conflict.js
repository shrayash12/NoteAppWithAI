"use strict";
/**
 * Detecting edits that two devices made to the same note at the same time.
 *
 * Every edit a phone sends carries `baseRevision`: the revision of the note
 * that the phone's text was built on. The server's `revision` goes up by one
 * with each edit. If an edit arrives whose base is not the revision the server
 * had just before it, another device got in between, and neither edit knows
 * about the other. That is a conflict.
 *
 * This file only decides what to do. It reads and writes nothing, so it can be
 * tested without a database. Nothing here logs note text.
 */
Object.defineProperty(exports, "__esModule", { value: true });
exports.DELETE_FIELD = void 0;
exports.isConflict = isConflict;
exports.sideOf = sideOf;
exports.revertFields = revertFields;
exports.planConflict = planConflict;
/** Written in place of a value to mean "remove this field". */
exports.DELETE_FIELD = "__delete_field__";
/** Fields that make up what a person wrote, and what a conflict is about. */
const CONTENT_FIELDS = [
    "title",
    "content",
    "checklistItems",
    "tags",
    "deletedAt",
];
function revisionOf(doc) {
    const value = doc.revision;
    return typeof value === "number" ? value : 0;
}
/** True when this write was made without knowing about the one before it. */
function isConflict(before, after) {
    if (!before || !after)
        return false; // created or deleted: not an edit
    const base = after.baseRevision;
    if (typeof base !== "number")
        return false; // an app that predates this
    const beforeRevision = revisionOf(before);
    if (revisionOf(after) <= beforeRevision)
        return false; // not an edit
    return base !== beforeRevision;
}
/** One side of a conflict, as stored in the conflict record. */
function sideOf(doc) {
    const side = {};
    for (const field of CONTENT_FIELDS) {
        if (doc[field] !== undefined)
            side[field] = doc[field];
    }
    side.updatedAt = doc.updatedAt ?? null;
    side.deviceId = doc.lastDeviceId ?? "";
    side.deviceName = doc.lastDeviceName ?? "";
    side.revision = revisionOf(doc);
    return side;
}
/** The fields that put a note back the way [before] had it. */
function revertFields(before, afterRevision) {
    const fields = {};
    for (const field of CONTENT_FIELDS) {
        fields[field] = before[field] === undefined ? exports.DELETE_FIELD : before[field];
    }
    fields.updatedAt = before.updatedAt ?? exports.DELETE_FIELD;
    fields.lastDeviceId = before.lastDeviceId ?? exports.DELETE_FIELD;
    fields.lastDeviceName = before.lastDeviceName ?? exports.DELETE_FIELD;
    // The revert keeps the revision, so it is never judged as an edit itself.
    fields.baseRevision = afterRevision;
    fields.hasConflict = true;
    return fields;
}
/**
 * Works out what to store when [after] conflicts with [before].
 *
 * @param before The note as it was just before the edit.
 * @param after The edit that arrived.
 * @param current The note as it is now, or undefined if it was removed.
 * @param open Unresolved conflict records of this note.
 * @param eventId Identifies this write, so a retry changes nothing.
 */
function planConflict(before, after, current, open, eventId) {
    // Already handled: the function ran twice for the same write.
    if (open.some((c) => Array.isArray(c.data.eventIds) &&
        c.data.eventIds.includes(eventId))) {
        return { conflict: null, note: null };
    }
    const local = sideOf(after);
    const remote = sideOf(before);
    // One device saving again and again while offline is one conflict, not many.
    const same = open.find((c) => {
        const l = c.data.local;
        return l?.deviceId && l.deviceId === local.deviceId;
    });
    const eventIds = [
        ...((same?.data.eventIds ?? []).slice(-20)),
        eventId,
    ];
    const conflict = same ?
        { id: same.id, isNew: false, data: { local, eventIds } } :
        {
            id: eventId,
            isNew: true,
            data: {
                status: "open",
                baseRevision: after.baseRevision,
                local,
                remote,
                eventIds,
            },
        };
    let note = null;
    if (current) {
        note = current.revision === after.revision ?
            // Nothing newer happened since: put the earlier version back, so the
            // edit that arrived late does not silently replace it.
            revertFields(before, revisionOf(after)) :
            // Something newer already happened: leave the note, just flag it.
            { hasConflict: true };
    }
    return { conflict, note };
}
//# sourceMappingURL=conflict.js.map