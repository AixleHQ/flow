import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { within } from '@testing-library/react';
import { useState } from 'react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildCloudAccessConnection, buildCloudAccessProps } from 'test/factories/cloudAccess';
import { renderPage, screen, userEvent } from 'test/renderPage';

import type { CloudAccessProps, CloudTab } from './cloudAccessActions';
import { CloudAccessDialog } from './CloudAccessDialog';

function Dialog({ cloudAccess, initialTab }: { cloudAccess: CloudAccessProps; initialTab: CloudTab }) {
  const [tab, setTab] = useState(initialTab);
  return (
    <CloudAccessDialog
      opened
      onClose={vi.fn()}
      projectId={3}
      cloudAccess={cloudAccess}
      tab={tab}
      onTabChange={setTab}
    />
  );
}

const openDialog = (cloudAccess: CloudAccessProps = buildCloudAccessProps(), initialTab: CloudTab = 'aws') => {
  renderPage(<Dialog cloudAccess={cloudAccess} initialTab={initialTab} />);
  return screen.findByRole('dialog', { name: 'Cloud access (OIDC)' });
};

describe('CloudAccessDialog', () => {
  beforeEach(() => vi.clearAllMocks());

  it('opens on the tab it is asked for, and switches between the clouds of the one issuer', async () => {
    const dialog = await openDialog(buildCloudAccessProps(), 'google');

    expect(within(dialog).getByText(/One issuer serves every cloud this project uses/)).toBeInTheDocument();
    expect(within(dialog).getByRole('tab', { name: 'Google Cloud' })).toHaveAttribute('aria-selected', 'true');
    expect(within(dialog).getByRole('table', { name: 'Which kind of role' })).toBeInTheDocument();
    expect(within(dialog).queryByText('sts.amazonaws.com')).not.toBeInTheDocument();

    await userEvent.click(within(dialog).getByRole('tab', { name: 'AWS' }));

    expect(within(dialog).getByText('sts.amazonaws.com')).toBeInTheDocument();
    expect(within(dialog).getByRole('row', { name: /prod-diagnose/ })).toBeInTheDocument();
    expect(within(dialog).queryByRole('table', { name: 'Which kind of role' })).not.toBeInTheDocument();
  });

  it('has an Azure tab with the audience Entra expects', async () => {
    const dialog = await openDialog(buildCloudAccessProps(), 'azure');

    expect(within(dialog).getByRole('tab', { name: 'Azure' })).toHaveAttribute('aria-selected', 'true');
    expect(within(dialog).getByText('api://AzureADTokenExchange')).toBeInTheDocument();
    expect(within(dialog).getByRole('row', { name: /^ops/ })).toBeInTheDocument();
  });

  it('leaves the Azure tab out while the page comes without Azure', async () => {
    const dialog = await openDialog(
      buildCloudAccessProps({ connection: buildCloudAccessConnection({ azure: undefined }) }),
    );

    expect(within(dialog).getByRole('tab', { name: 'AWS' })).toBeInTheDocument();
    expect(within(dialog).queryByRole('tab', { name: 'Azure' })).not.toBeInTheDocument();
  });

  it('says a disconnected issuer is refused by every cloud, and reconnects', async () => {
    const dialog = await openDialog(
      buildCloudAccessProps({ connection: buildCloudAccessConnection({ status: 'inactive' }) }),
    );

    expect(
      within(dialog).getByText(/AWS, Google Cloud and Azure refuse every token from this project/),
    ).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Reconnect' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/3/cloud_access/connect',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('offers no Reconnect to someone who cannot manage it', async () => {
    const dialog = await openDialog(
      buildCloudAccessProps({ canManage: false, connection: buildCloudAccessConnection({ status: 'inactive' }) }),
    );

    expect(within(dialog).getByText(/AWS, Google Cloud and Azure refuse every token/)).toBeInTheDocument();
    expect(within(dialog).queryByRole('button', { name: 'Reconnect' })).not.toBeInTheDocument();
  });

  it("offers to create the project's issuer while there is none, on the tab it opened", async () => {
    const dialog = await openDialog(buildCloudAccessProps({ connection: null }), 'google');

    expect(within(dialog).getByRole('tab', { name: 'Google Cloud' })).toHaveAttribute('aria-selected', 'true');
    expect(within(dialog).getByRole('tab', { name: 'Azure' })).toBeInTheDocument();
    expect(within(dialog).getByText(/Google Cloud trusts an issuer URL that Flow creates/)).toBeInTheDocument();
    expect(within(dialog).queryByRole('table', { name: 'Which kind of role' })).not.toBeInTheDocument();

    await userEvent.click(within(dialog).getByRole('tab', { name: 'AWS' }));
    expect(within(dialog).getByText(/AWS trusts an issuer URL that Flow creates/)).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole('button', { name: 'Create issuer' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/3/cloud_access/connect',
      {},
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('offers no Create issuer to someone who cannot manage it', async () => {
    const dialog = await openDialog(buildCloudAccessProps({ canManage: false, connection: null }));

    expect(within(dialog).getByText(/AWS trusts an issuer URL that Flow creates/)).toBeInTheDocument();
    expect(within(dialog).queryByRole('button', { name: 'Create issuer' })).not.toBeInTheDocument();
  });
});
