import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { buildCompanyTemplate } from 'test/factories/template';
import { renderAuthedPage, screen, userEvent } from 'test/renderPage';

import CompanyIndexPage from './CompanyIndexPage';

describe('Templates/CompanyIndexPage', () => {
  it("lists the company's templates with their publisher, and filters them", async () => {
    renderAuthedPage(<CompanyIndexPage />, {
      props: {
        templates: [
          buildCompanyTemplate(),
          buildCompanyTemplate({
            identifier: 'company--acme/support-agent',
            slug: 'support-agent',
            name: 'Support agent',
            kind: 'agent',
            summary: 'Answers tickets.',
            publishedBy: null,
          }),
        ],
      },
    });

    expect(screen.getByRole('heading', { level: 1, name: 'Company templates' })).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Weekly digest' })).toHaveAttribute(
      'href',
      '/templates/company--acme/weekly-digest',
    );
    expect(screen.getByText(/v1 · Dana Reyes/)).toBeInTheDocument();

    await userEvent.click(screen.getByRole('radio', { name: 'Agent' }));
    expect(screen.queryByRole('link', { name: 'Weekly digest' })).not.toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Support agent' })).toBeInTheDocument();
  });

  it('says where templates come from when the company has none', () => {
    renderAuthedPage(<CompanyIndexPage />, { props: { templates: [] } });

    expect(screen.getByText('No company templates yet')).toBeInTheDocument();
    expect(screen.getByText(/Publish as template on a workflow/)).toBeInTheDocument();
  });
});
