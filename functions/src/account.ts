/**
 * Removing a person's files when they delete their account.
 *
 * Takes the bucket as an argument so it can be tested without Firebase.
 * Nothing here logs file names or note text.
 */

/** The parts of a Storage bucket that are used here. */
export interface FileBucket {
  file(path: string): {delete(): Promise<unknown>};
  deleteFiles(query: {prefix: string}): Promise<unknown>;
}

const NOTE_STORAGE_FIELDS = [
  "imagePath",
  "originalImagePath",
  "voicePath",
  "pdfPath",
];

/** The only folders note attachments are uploaded to. */
const NOTE_FILE_FOLDERS = ["photos", "voice_notes", "drawings", "pdfs"];

/**
 * The Storage path behind a note's download link, or null when it isn't one of
 * the app's attachments. The link is data the person's own app wrote, so it
 * must not be able to point the deletion anywhere else.
 */
export function noteFilePath(url: unknown): string | null {
  if (typeof url !== "string" ||
      !url.startsWith("https://firebasestorage.googleapis.com/")) {
    return null;
  }
  const match = url.match(/\/o\/([^?]+)/);
  if (!match) return null;
  let path: string;
  try {
    path = decodeURIComponent(match[1]);
  } catch {
    return null;
  }
  const parts = path.split("/");
  const ok = parts.length === 2 && NOTE_FILE_FOLDERS.includes(parts[0]) &&
    parts[1].length > 0;
  return ok ? path : null;
}

/** Removes every backup file of one user. Throws if any can't be removed. */
export async function deleteBackups(
  bucket: FileBucket,
  uid: string
): Promise<void> {
  // An empty id would widen the prefix to everyone's backups.
  if (!uid || uid.includes("/")) throw new Error("Invalid user id");
  await bucket.deleteFiles({prefix: `backups/${uid}/`});
}

/** Removes the files the notes link to. A failure doesn't stop the rest. */
export async function deleteNoteFiles(
  bucket: FileBucket,
  notes: Array<Record<string, unknown>>
): Promise<void> {
  const paths = new Set<string>();
  for (const note of notes) {
    for (const field of NOTE_STORAGE_FIELDS) {
      const path = noteFilePath(note[field]);
      if (path) paths.add(path);
    }
  }
  const all = [...paths];
  let failed = 0;
  for (let i = 0; i < all.length; i += 20) {
    const results = await Promise.allSettled(
      all.slice(i, i + 20).map((p) => bucket.file(p).delete())
    );
    failed += results.filter((r) => r.status === "rejected").length;
  }
  if (failed > 0) {
    console.warn(`deleteAccount: ${failed} note file(s) were not deleted`);
  }
}
