const test = require("node:test");
const assert = require("node:assert");
const {noteFilePath, deleteBackups, deleteNoteFiles} = require("../lib/account");

const link = (path) => "https://firebasestorage.googleapis.com/v0/b/demo/o/" +
  encodeURIComponent(path) + "?alt=media&token=t";

function fakeBucket(files) {
  const left = new Set(files);
  return {
    left,
    file: (path) => ({delete: async () => {
      if (!left.delete(path)) throw new Error("not found");
    }}),
    deleteFiles: async ({prefix}) => {
      for (const f of [...left]) if (f.startsWith(prefix)) left.delete(f);
    },
  };
}

test("only note attachments can be named by a link", () => {
  assert.equal(noteFilePath(link("photos/a.jpg")), "photos/a.jpg");
  assert.equal(noteFilePath(link("voice_notes/v.m4a")), "voice_notes/v.m4a");
  for (const bad of [
    link("backups/other/b.snbk"), link("profile_photos/other.jpg"),
    link("photos/x/y.jpg"), link("photos/"), "/var/mobile/photos/a.jpg",
    "https://example.com/o/photos%2Fa.jpg", "https://firebasestorage.googleapis.com/v0/b/demo/o/%E0%A4%A",
    undefined, 7,
  ]) assert.equal(noteFilePath(bad), null, String(bad));
});

test("all of one user's backups go, nobody else's", async () => {
  const bucket = fakeBucket([
    "backups/me/1.snbk", "backups/me/2.snbk", "backups/me2/1.snbk", "backups/other/1.snbk",
  ]);
  await deleteBackups(bucket, "me");
  assert.deepEqual([...bucket.left], ["backups/me2/1.snbk", "backups/other/1.snbk"]);
  await assert.rejects(deleteBackups(bucket, ""));
  assert.equal(bucket.left.size, 2);
});

test("a failed backup deletion is reported, not swallowed", async () => {
  const bucket = {deleteFiles: async () => {
    throw new Error("denied");
  }};
  await assert.rejects(deleteBackups(bucket, "me"));
});

test("note files are removed once, and a missing one stops nothing", async () => {
  const bucket = fakeBucket(["photos/a.jpg", "pdfs/d.pdf", "photos/keep.jpg"]);
  await deleteNoteFiles(bucket, [
    {imagePath: link("photos/gone.jpg"), originalImagePath: link("photos/a.jpg")},
    {imagePath: link("photos/a.jpg"), pdfPath: link("pdfs/d.pdf")},
    {voicePath: "/a/phone/path.m4a"},
  ]);
  assert.deepEqual([...bucket.left], ["photos/keep.jpg"]);
});
