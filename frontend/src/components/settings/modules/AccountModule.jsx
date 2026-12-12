import React from 'react';
import { User } from 'lucide-react';
import WindowsDownload from '../../chrome/WindowsDownload.jsx';
import ChangePasswordForm from '../ChangePasswordForm.jsx';
import { useAuth } from '../../../contexts/AuthContext.jsx';
import { useOrganization } from '../../../contexts/OrganizationContext.jsx';

export default function AccountModule() {
  const { user } = useAuth();
  const { currentOrganization } = useOrganization();
  return (
    <div className="space-y-6 animate-fadeIn">
      <div className="p-4 bg-bg-surface rounded-lg border border-border-subtle flex items-center gap-4">
        <div className="w-12 h-12 rounded-full bg-blue-500/20 flex items-center justify-center text-text-accent">
          <User size={24} />
        </div>
        <div>
          <h3 className="text-text-primary font-medium">Logged in as</h3>
          <p className="text-text-muted text-sm">{user?.email || 'user@example.com'}</p>
        </div>
      </div>

      <WindowsDownload />

      <div className="border-t border-border-subtle pt-6">
        <h3 className="text-lg font-medium text-text-primary mb-4">Change Password</h3>
        <ChangePasswordForm
          organizationId={currentOrganization?.id}
          confirmLabel="Confirm New Password"
        />
      </div>
    </div>
  );
}
