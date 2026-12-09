# Connected Memory on iPhone

This draft builds on PR #11. That base includes confirmed commitments and reminder retries, account-scoped storage, and the existing Save Thought, Lock Screen, Dynamic Island, Siri Shortcuts, Apple Calendar, and subscription routes. The standalone Build 34 Mac meeting recorder is not in this GitHub branch.

## Included

- Save typed text or a recording from the existing Thoughts editor. A finished recording is checkpointed locally before a final save; use Close to keep an unsaved draft or Discard to remove it. Save is an atomic store write. Recovery keeps the original ID so a retry won't duplicate the thought. The iPhone session no longer ends at the editor's earlier one-minute timer; the existing two-minute audio limit still applies. No speech pause ends a Save Thought session. The device transcriber can still stop early; review the audio when the transcript is incomplete.
- Say or type “Save this thought: offer student pricing.” The original words are stored on the device, and Max confirms only after the store returns success. The medium Home Screen widget opens the existing thought editor.
- Open **Project Resume → Connected Memory** or say “Connect my thoughts about customer retention.” Search looks at current saved thoughts on this device, notes, reviewed facts, meetings/life events, and commitments. Explicit search uses keywords plus bounded on-device English sentence similarity when available. Recency only breaks close matches. The local ranking never sends the archive or embeddings to a provider.
- Create, rename, archive, and delete projects and link sources yourself. Selecting a project limits retrieval before semantic comparison. Deleting a project unlinks sources without deleting originals. Existing legacy project labels still open through Project Resume.
- View recurring topics with dated source links and unfinished commitments. Recurring topics identify words found on different days, not inferred conclusions. Optional in-app suggestions require lexical evidence, appear at most once per 15 minutes in an active app session, and can be dismissed or marked useful. They do not schedule anything or read other apps.

## Data and release limits

No database migration: PostgreSQL full-text search, pgvector, and Supabase row-level policies are candidates for an explicitly enabled multi-device version. This version avoids a second cloud copy or a background indexing service. Project links and feedback use the existing account-scoped app store and account deletion path. The local index reads existing sources; it keeps no text or embedding cache. Source deletion removes a note, fact, or event from new search results and clears its new graph links and feedback. Deletion of audio or cloud-synced thoughts and cross-device project sync are separate work. Draft recovery applies after stop/finalization or a captured background transition; it does not recover unsaved in-memory audio from a force-quit during an active recording.

Not implemented here: multi-speaker transcription, meeting action extraction, document ingestion, background weekly insights or quiet-hour delivery, open-ended thinking mode, guaranteed transcription of extended recordings, or Supabase sync. No schema, entitlement, production deployment, or TestFlight changes.

## Verification

- Record a thought, pause 30 seconds in the middle, and finish while still inside the audio limit. Verify the original words and that playback contains both sides of the pause. Check while offline, when interrupted, after reopening the editor, and after retrying Save. Trying a new account must never load the previous draft.
- Save a six-month-old idea and a more recent unrelated entry. Search from **Connected Memory** and inspect the old source and date. Try English paraphrases on real hardware, with and without on-device embeddings. Confirm nearby topics don't pull from another selected project, and that old values disappear after correction or deletion.
- Link two dated sources to one project, verify the repeated-topic evidence, then delete or move one source. Disable suggestions, verify they no longer surface, and check that dismissed and archived sources don't reappear proactively.
- On a real iPhone test the Home Screen widget, existing Lock Screen/Dynamic Island and Action Button entrances, notification permissions and reminder delivery, and active and expired subscriptions. Unsigned simulator builds alone do not verify these behaviors.
