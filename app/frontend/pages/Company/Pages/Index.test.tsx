import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { buildCompanySharedPage } from 'test/factories/page';
import { renderAuthedPage, screen } from 'test/renderPage';

import CompanyPagesIndex from './Index';

describe('Company/Pages/Index', () => {
  it('opens a shared page in a new tab through Flow, and names its project', () => {
    renderAuthedPage(<CompanyPagesIndex />, { props: { pages: [buildCompanySharedPage()] } });

    const link = screen.getByRole('link', { name: 'Factory report' });
    expect(link).toHaveAttribute('href', '/company/pages/31/open');
    expect(link).toHaveAttribute('target', '_blank');
    expect(screen.getByText('Factory')).toBeInTheDocument();
    expect(screen.getByText('What the Factory shipped this week')).toBeInTheDocument();
  });

  it('shows why a page cannot be opened instead of a link', () => {
    renderAuthedPage(<CompanyPagesIndex />, {
      props: { pages: [buildCompanySharedPage({ title: 'Last month', unavailableReason: 'Expired' })] },
    });

    expect(screen.queryByRole('link', { name: 'Last month' })).not.toBeInTheDocument();
    expect(screen.getByText('Last month')).toBeInTheDocument();
    expect(screen.getByText('Expired')).toBeInTheDocument();
  });

  it('says how a page gets here when none is shared', () => {
    renderAuthedPage(<CompanyPagesIndex />, { props: { pages: [] } });

    expect(screen.getByText('No shared pages yet')).toBeInTheDocument();
  });
});
