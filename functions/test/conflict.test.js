// Run with: npm test  (builds first, then uses Node's built-in test runner)
const test = require("node:test");
const assert = require("node:assert/strict");
const {
  isConflict, planConflict, revertFields, DELETE_FIELD,
} = require("../lib/conflict");

const note = (o) => ({
  title: "T", content: "c", revision: 10, baseRevision: 9,
  lastDeviceId: "A", lastDeviceName: "Android", ...o,
});

test("an edit built on the latest revision is not a conflict", () => {
  const before = note({revision: 10});
  const after = note({revision: 11, baseRevision: 10, content: "x"});
  assert.equal(isConflict(before, after), false);
});

test("two devices editing from revision 10: the second one conflicts", () => {
  // Android got there first: 10 -> 11. iPhone also built on 10.
  const afterAndroid = note({revision: 11, baseRevision: 10});
  const iphone = note({revision: 12, baseRevision: 10, lastDeviceId: "I"});
  assert.equal(isConflict(afterAndroid, iphone), true);
});

test("a chain of the same device's own saves is not a conflict", () => {
  const save1 = note({revision: 11, baseRevision: 10});
  const save2 = note({revision: 12, baseRevision: 11});
  assert.equal(isConflict(save1, save2), false);
});

test("writes that do not change the revision are ignored", () => {
  const before = note({revision: 10});
  assert.equal(isConflict(before, note({revision: 10, baseRevision: 3})), false);
});

test("old apps that send no baseRevision are ignored", () => {
  const before = note({revision: 10});
  const after = {...note({revision: 11}), baseRevision: undefined};
  assert.equal(isConflict(before, after), false);
});

test("creating or removing a note is not a conflict", () => {
  assert.equal(isConflict(undefined, note({})), false);
  assert.equal(isConflict(note({}), undefined), false);
});

test("three devices: each stale edit conflicts", () => {
  let server = note({revision: 10});
  const edits = ["A", "B", "C"].map((d) =>
    note({revision: 0, baseRevision: 10, lastDeviceId: d}));
  const results = [];
  for (const e of edits) {
    const after = {...e, revision: server.revision + 1};
    results.push(isConflict(server, after));
    server = after;
  }
  assert.deepEqual(results, [false, true, true]);
});

test("delete versus edit: a trash that missed an edit conflicts", () => {
  const edited = note({revision: 11, baseRevision: 10, content: "edited"});
  const trash = note({
    revision: 12, baseRevision: 10, lastDeviceId: "I",
    deletedAt: "T", content: "c",
  });
  assert.equal(isConflict(edited, trash), true);
  const plan = planConflict(edited, trash, trash, [], "e1");
  assert.equal(plan.conflict.data.local.deletedAt, "T"); // the delete is kept
  assert.equal(plan.conflict.data.remote.deletedAt, undefined);
  assert.equal(plan.conflict.data.remote.content, "edited"); // the edit is kept
  // the note goes back to the edited, undeleted version
  assert.equal(plan.note.deletedAt, DELETE_FIELD);
  assert.equal(plan.note.content, "edited");
});

test("a conflict keeps both versions and puts the earlier one back", () => {
  const before = note({revision: 11, content: "android text"});
  const after = note({
    revision: 12, baseRevision: 10, content: "iphone text", lastDeviceId: "I",
    lastDeviceName: "iOS",
  });
  const plan = planConflict(before, after, after, [], "evt1");
  assert.equal(plan.conflict.isNew, true);
  assert.equal(plan.conflict.data.status, "open");
  assert.equal(plan.conflict.data.baseRevision, 10);
  assert.equal(plan.conflict.data.local.content, "iphone text");
  assert.equal(plan.conflict.data.local.deviceName, "iOS");
  assert.equal(plan.conflict.data.remote.content, "android text");
  assert.equal(plan.note.content, "android text");
  assert.equal(plan.note.hasConflict, true);
  assert.equal(plan.note.baseRevision, 12);
});

test("if the note moved on meanwhile it is only flagged, not reverted", () => {
  const before = note({revision: 11});
  const after = note({revision: 12, baseRevision: 10});
  const current = note({revision: 13, content: "newer"});
  const plan = planConflict(before, after, current, [], "evt1");
  assert.deepEqual(plan.note, {hasConflict: true});
  assert.ok(plan.conflict); // still recorded
});

test("a retried event changes nothing", () => {
  const before = note({revision: 11});
  const after = note({revision: 12, baseRevision: 10});
  const first = planConflict(before, after, after, [], "evt1");
  const again = planConflict(before, after, after, [
    {id: "evt1", data: first.conflict.data},
  ], "evt1");
  assert.equal(again.conflict, null);
  assert.equal(again.note, null);
});

test("repeated saves from one offline device are one conflict", () => {
  const before = note({revision: 11});
  const save1 = note({revision: 12, baseRevision: 10, lastDeviceId: "I", content: "v1"});
  const first = planConflict(before, save1, save1, [], "e1");
  const reverted = note({revision: 12, content: "c"});
  const save2 = note({revision: 13, baseRevision: 11, lastDeviceId: "I", content: "v2"});
  const second = planConflict(reverted, save2, save2, [
    {id: "e1", data: first.conflict.data},
  ], "e2");
  assert.equal(second.conflict.isNew, false);
  assert.equal(second.conflict.id, "e1");
  assert.equal(second.conflict.data.local.content, "v2");
  assert.ok(second.conflict.data.eventIds.includes("e1"));
  assert.ok(second.conflict.data.eventIds.includes("e2"));
});

test("different devices make separate conflicts", () => {
  const before = note({revision: 11});
  const fromI = note({revision: 12, baseRevision: 10, lastDeviceId: "I"});
  const first = planConflict(before, fromI, fromI, [], "e1");
  const fromW = note({revision: 13, baseRevision: 10, lastDeviceId: "W"});
  const second = planConflict(fromI, fromW, fromW, [
    {id: "e1", data: first.conflict.data},
  ], "e2");
  assert.equal(second.conflict.isNew, true);
});

test("revertFields removes fields the earlier version did not have", () => {
  const fields = revertFields({title: "T", content: "c", revision: 11}, 12);
  assert.equal(fields.deletedAt, DELETE_FIELD);
  assert.equal(fields.checklistItems, DELETE_FIELD);
});
