-- Plane #10543 (0126_remove_page_parent) & #10514 (0127_clear_workspace_invitation_message)
ALTER TABLE pages DROP COLUMN IF EXISTS parent_id;
UPDATE workspace_member_invites SET message = NULL WHERE message LIKE '%token=%';
