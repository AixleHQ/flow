import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { buildCompanySharedPage } from 'test/factories/page';
import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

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

  it('greys out a page that cannot be opened and says why on hover', async () => {
    renderAuthedPage(<CompanyPagesIndex />, {
      props: { pages: [buildCompanySharedPage({ title: 'Last month', unavailableReason: 'Expired' })] },
    });

    expect(screen.queryByRole('link', { name: 'Last month' })).not.toBeInTheDocument();
    const title = screen.getByText('Last month');
    expect(title).toHaveAttribute('aria-disabled', 'true');

    await userEvent.hover(title);
    expect(await screen.findByRole('tooltip')).toHaveTextContent('Expired');
  });

  it('says how a page gets here when none is shared', () => {
    renderAuthedPage(<CompanyPagesIndex />, { props: { pages: [] } });

    expect(screen.getByText('No shared pages yet')).toBeInTheDocument();
  });
});
