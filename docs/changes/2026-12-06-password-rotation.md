# Hosted password rotation and recovery

The operator approved delegating the 12-character minimum to Supabase Auth and
requiring the current password for signed-in changes. The official Email provider
showed a minimum of 12 before rollout. The operator enabled both current-password
verification and secure password change.

The database deployment role owns the trigger function. The migration retains the
Auth-managed table's trigger binding and replaces its function with a nonprivileged
pass-through. It checks the old function body first. The revert restores that body.
Existing accounts and passwords need no data migration.

Both signed-in forms submit the current password. An older session can request an
email verification code. The email recovery page uses the recovery session issued
by Auth. Only successful changes reach the existing audit path.

Fully validated against an isolated Auth service and mail catcher with synthetic
data. The original update failed on an existing account. After migration the same
account rotated its password and signed back in. The service rejected a short
replacement, required the current password for a normal session, accepted an email
recovery link, and verified an emailed code for an older session.
