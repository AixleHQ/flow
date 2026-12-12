import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { buildSharedPermissions, buildSharedSettings } from 'test/factories/sharedProps';
import { renderAuthedPage, screen } from 'test/renderPage';

import { SettingsTabs } from './SettingsTabs';

describe('Company/Settings/SettingsTabs', () => {
  it('shows the Runners tab only while externalRunners is on', () => {
    const { unmount } = renderAuthedPage(
      <SettingsTabs active="general" companyName="Acme">
        <p>General settings</p>
      </SettingsTabs>,
    );
    expect(screen.getByRole('tab', { name: 'General' })).toBeInTheDocument();
    expect(screen.queryByRole('tab', { name: 'Runners' })).not.toBeInTheDocument();
    unmount();

    renderAuthedPage(
      <SettingsTabs active="general" companyName="Acme">
        <p>General settings</p>
      </SettingsTabs>,
      { props: { features: { externalRunners: true } } },
    );
    expect(screen.getByRole('tab', { name: 'Runners' })).toBeInTheDocument();
  });

  it('shows the Partner tab to admins only, and only while agencies are on', () => {
    const tabs = (
      <SettingsTabs active="general" companyName="Acme">
        <p>General settings</p>
      </SettingsTabs>
    );

    const agencies = buildSharedSettings({ agencies: true });
    const { unmount } = renderAuthedPage(tabs, { props: { settings: agencies } });
    expect(screen.getByRole('tab', { name: 'Partner' })).toBeInTheDocument();
    unmount();

    const { unmount: unmountMember } = renderAuthedPage(tabs, {
      props: { settings: agencies, permissions: buildSharedPermissions({ isAdmin: false }) },
    });
    expect(screen.queryByRole('tab', { name: 'Partner' })).not.toBeInTheDocument();
    unmountMember();

    renderAuthedPage(tabs);
    expect(screen.queryByRole('tab', { name: 'Partner' })).not.toBeInTheDocument();
  });

  it("shows the Google Workspace tab to the company's own admins only", () => {
    const tabs = (
      <SettingsTabs active="general" companyName="Acme">
        <p>General settings</p>
      </SettingsTabs>
    );

    const { unmount } = renderAuthedPage(tabs, {
      props: { permissions: buildSharedPermissions({ isClientAdmin: true }) },
    });
    expect(screen.getByRole('tab', { name: 'Google Workspace' })).toBeInTheDocument();
    unmount();

    renderAuthedPage(tabs, { props: { permissions: buildSharedPermissions({ isClientAdmin: false }) } });
    expect(screen.queryByRole('tab', { name: 'Google Workspace' })).not.toBeInTheDocument();
  });
});
