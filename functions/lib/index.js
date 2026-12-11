"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.onNoteWritten = exports.revenueCatWebhook = exports.deleteAccount = exports.getUsageStatus = exports.runAIAction = void 0;
const admin = require("firebase-admin");
const https_1 = require("firebase-functions/v2/https");
const firestore_1 = require("firebase-functions/v2/firestore");
const conflict_1 = require("./conflict");
const params_1 = require("firebase-functions/params");
const generative_ai_1 = require("@google/generative-ai");
const subscription_1 = require("./subscription");
admin.initializeApp();
const geminiApiKey = (0, params_1.defineSecret)("GEMINI_API_KEY");
const revenueCatWebhookSecret = (0, params_1.defineSecret)("REVENUECAT_WEBHOOK_SECRET");
function buildPrompt(action, text, targetLanguage) {
    switch (action) {
        case "enhance":
            return ("Improve the grammar, clarity, and style of the following note. " +
                "Keep the original meaning, tone, and language. Return ONLY the " +
                `improved text with no preamble or explanation:\n\n${text}`);
        case "summarize":
            return ("Summarize the following note in 2-4 concise sentences. Return " +
                `ONLY the summary with no preamble or explanation:\n\n${text}`);
        case "translate":
            return (`Translate the following note into ${targetLanguage}. Return ONLY ` +
                `the translated text with no preamble or explanation:\n\n${text}`);
    }
}
exports.runAIAction = (0, https_1.onCall)({ secrets: [geminiApiKey], region: "us-central1" }, async (request) => {
    if (!request.auth) {
        throw new https_1.HttpsError("unauthenticated", "You must be signed in to use AI features.");
    }
    const uid = request.auth.uid;
    const { action, text, targetLanguage } = request.data;
    if (!text || !text.trim()) {
        throw new https_1.HttpsError("invalid-argument", "Add some text first.");
    }
    if (action === "translate" && !targetLanguage) {
        throw new https_1.HttpsError("invalid-argument", "A target language is required for translation.");
    }
    if (!["enhance", "summarize", "translate"].includes(action)) {
        throw new https_1.HttpsError("invalid-argument", "Unknown action.");
    }
    // Server-side quota check — must happen before the paid Gemini call so
    // a client can never bypass limits by skipping its own local check.
    await (0, subscription_1.consumeQuota)(uid, action);
    const genAI = new generative_ai_1.GoogleGenerativeAI(geminiApiKey.value());
    const model = genAI.getGenerativeModel({ model: "gemini-flash-latest" });
    const prompt = buildPrompt(action, text, targetLanguage);
    let output;
    try {
        const result = await model.generateContent(prompt);
        output = result.response.text().trim();
    }
    catch (e) {
        console.error("Gemini call failed", e);
        await (0, subscription_1.refundQuota)(uid, action);
        throw new https_1.HttpsError("internal", `AI request failed: ${e}`);
    }
    if (!output) {
        await (0, subscription_1.refundQuota)(uid, action);
        throw new https_1.HttpsError("internal", "The AI returned an empty response.");
    }
    return { result: output };
});
exports.getUsageStatus = (0, https_1.onCall)({ region: "us-central1" }, async (request) => {
    if (!request.auth) {
        throw new https_1.HttpsError("unauthenticated", "You must be signed in.");
    }
    return (0, subscription_1.getUsageSummary)(request.auth.uid);
});
// Fields on a note document that may hold a Firebase Storage download URL.
const NOTE_STORAGE_FIELDS = [
    "imagePath",
    "originalImagePath",
    "voicePath",
    "pdfPath",
];
// Permanently deletes a user's account: their uploaded files, all Firestore
// data, and the Firebase Auth account itself. Routed through a callable
// (rather than client-side `currentUser.delete()`) so it isn't subject to
// Firebase Auth's "requires-recent-login" restriction — the callable only
// needs a valid ID token, not a freshly-issued one.
exports.deleteAccount = (0, https_1.onCall)({ region: "us-central1" }, async (request) => {
    if (!request.auth) {
        throw new https_1.HttpsError("unauthenticated", "You must be signed in.");
    }
    const uid = request.auth.uid;
    const userRef = admin.firestore().collection("users").doc(uid);
    const bucket = admin.storage().bucket();
    // Best-effort: delete each note's Storage files before wiping Firestore.
    const notesSnap = await userRef.collection("notes").get();
    for (const doc of notesSnap.docs) {
        const data = doc.data();
        for (const field of NOTE_STORAGE_FIELDS) {
            const url = data[field];
            if (typeof url === "string" &&
                url.startsWith("https://firebasestorage.googleapis.com/")) {
                try {
                    const match = url.match(/\/o\/([^?]+)/);
                    if (match) {
                        await bucket.file(decodeURIComponent(match[1])).delete();
                    }
                }
                catch (e) {
                    console.warn(`deleteAccount: failed to delete storage file for note ${doc.id}:`, e);
                }
            }
        }
    }
    try {
        await bucket.file(`profile_photos/${uid}.jpg`).delete();
    }
    catch (e) {
        // No profile photo set — expected for most users.
    }
    // Wipe Firestore: the users/{uid} doc and its notes subcollection.
    await admin.firestore().recursiveDelete(userRef);
    // Finally, delete the Auth account itself.
    await admin.auth().deleteUser(uid);
    return { success: true };
});
// Maps RevenueCat product identifiers to internal plan names. These must
// match exactly the product IDs configured in App Store Connect / Google
// Play Console / RevenueCat.
const PRODUCT_TO_PLAN = {
    "smartnotes_pro_monthly": "pro_monthly",
    "smartnotes_pro_yearly": "pro_yearly",
};
exports.revenueCatWebhook = (0, https_1.onRequest)({ secrets: [revenueCatWebhookSecret], region: "us-central1" }, async (req, res) => {
    if (req.headers.authorization !== revenueCatWebhookSecret.value()) {
        res.status(401).send("Unauthorized");
        return;
    }
    const event = req.body?.event;
    if (!event) {
        res.status(400).send("Missing event");
        return;
    }
    const uid = event.app_user_id;
    const plan = PRODUCT_TO_PLAN[event.product_id];
    if (!uid || !plan) {
        console.warn("Unrecognized RevenueCat webhook event", {
            uid,
            productId: event.product_id,
            type: event.type,
        });
        res.status(200).send("Ignored");
        return;
    }
    try {
        switch (event.type) {
            case "INITIAL_PURCHASE":
            case "RENEWAL":
            case "PRODUCT_CHANGE":
            case "UNCANCELLATION":
                await (0, subscription_1.setSubscriptionState)(uid, {
                    plan,
                    planStatus: "active",
                    periodEndMs: event.expiration_at_ms ?? null,
                    resetUsage: event.type === "INITIAL_PURCHASE" || event.type === "RENEWAL",
                    revenueCatAppUserId: uid,
                });
                break;
            case "EXPIRATION":
                await (0, subscription_1.setSubscriptionState)(uid, {
                    plan,
                    planStatus: "inactive",
                    periodEndMs: null,
                    resetUsage: false,
                    revenueCatAppUserId: uid,
                });
                break;
            default:
                // CANCELLATION (still active until period end), BILLING_ISSUE, etc.
                // require no state change here.
                break;
        }
        res.status(200).send("OK");
    }
    catch (e) {
        console.error("Failed to process RevenueCat webhook", e);
        res.status(500).send("Internal error");
    }
});
/** Turns the markers in a plan into real Firestore values. */
function toFirestoreValues(fields) {
    const out = {};
    for (const [key, value] of Object.entries(fields)) {
        out[key] = value === conflict_1.DELETE_FIELD ?
            admin.firestore.FieldValue.delete() : value;
    }
    return out;
}
/**
 * Catches edits made on two devices from the same revision.
 *
 * Neither edit is lost: the earlier one stays as the note, the later one is
 * kept in users/{uid}/notes/{noteId}/conflicts until the person chooses. Note
 * text is never written to the logs.
 */
exports.onNoteWritten = (0, firestore_1.onDocumentWritten)("users/{uid}/notes/{noteId}", async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after || !(0, conflict_1.isConflict)(before, after))
        return;
    const db = admin.firestore();
    const noteRef = event.data.after.ref;
    await db.runTransaction(async (tx) => {
        const [currentSnap, openSnap] = await Promise.all([
            tx.get(noteRef),
            tx.get(noteRef.collection("conflicts").where("status", "==", "open")),
        ]);
        const plan = (0, conflict_1.planConflict)(before, after, currentSnap.exists ? currentSnap.data() : undefined, openSnap.docs.map((d) => ({ id: d.id, data: d.data() })), event.id);
        if (plan.conflict) {
            const ref = noteRef.collection("conflicts").doc(plan.conflict.id);
            if (plan.conflict.isNew) {
                tx.create(ref, {
                    ...plan.conflict.data,
                    detectedAt: admin.firestore.FieldValue.serverTimestamp(),
                });
            }
            else {
                tx.update(ref, plan.conflict.data);
            }
        }
        if (plan.note)
            tx.update(noteRef, toFirestoreValues(plan.note));
    });
    console.log(`Conflict recorded for a note of user ${event.params.uid}: ` +
        `base ${after.baseRevision}, was ${before.revision}`);
});
//# sourceMappingURL=index.js.map