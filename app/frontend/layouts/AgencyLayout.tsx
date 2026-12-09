import { usePage } from '@inertiajs/react';
import { Alert } from '@mantine/core';
import type { ReactNode } from 'react';

import type { SharedProps } from 'shared/ui';

import { AuthLayout } from './AuthLayout';

/** Shared by every page of the agency console (Web::Agency::ApplicationController). */
export interface AgencyShared {
  id: number;
  slug: string;
  name: string;
  state: 'active' | 'suspended' | 'terminated';
  role: 'admin' | 'member';
  canManage: boolean;
}

export type AgencyPageProps = SharedProps & { agency: AgencyShared };

/** The agency console (docs/design/agency-partners.md §8.1), in the app's own shell. */
export function AgencyLayout({ children }: { children: ReactNode }) {
  const { agency } = usePage<AgencyPageProps>().props;

  return (
    <AuthLayout agency={{ slug: agency.slug, name: agency.name, state: agency.state }}>
      {agency.state === 'suspended' && (
        <Alert color="yellow" mb="md" title="This agency is suspended">
          Its people have no access to its clients until we reactivate it.
        </Alert>
      )}
      {children}
    </AuthLayout>
  );
}
