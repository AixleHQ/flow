import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { act, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import {
  buildAwsOidcActivity,
  buildAwsOidcConnection,
  buildAwsOidcRole,
  buildAwsOidcVerifyResult,
} from 'test/factories/awsOidc';
import { answerFetch } from 'test/fetchStub';
import { renderPage, screen, userEvent } from 'test/renderPage';

import type { AwsOidcConnection } from './awsOidcActions';
import { AwsOidcPanel } from './AwsOidcPanel';

const VERIFY_ROUTE = 'POST /company/projects/3/cloud_access/aws_roles/1/verify';

const openPanel = (connection: AwsOidcConnection = buildAwsOidcConnection(), canManage = true) => {
  const { container } = renderPage(<AwsOidcPanel projectId={3} connection={connection} canManage={canManage} />);
  return container;
};

describe('AwsOidcPanel', () => {
  beforeEach(() => vi.clearAllMocks());

  it('shows the issuer and audience to copy, and the roles', () => {
    const panel = openPanel();

    expect(within(panel).getByText('https://flow.example.com/oidc/9fK2abc')).toBeInTheDocument();
    expect(within(panel).getByText('sts.amazonaws.com')).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy issuer url' })).toBeInTheDocument();
    expect(within(panel).getByRole('button', { name: 'Copy audience' })).toBeInTheDocument();

    const row = within(panel).getByRole('row', { name: /prod-diagnose/ });
    expect(within(row).getByText('arn:aws:iam::123456789012:role/flow-diagnose')).toBeInTheDocument();
    expect(within(row).getByText('eu-west-1')).toBeInTheDocument();
    expect(within(row).getByText('60 min')).toBeInTheDocument();
  });

  it('verifies a role and shows the role AWS assumed', async () => {
    answerFetch({ [VERIFY_ROUTE]: buildAwsOidcVerifyResult() });
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Verify prod-diagnose' }));

    expect(
      await within(panel).findByText(
        'Verified: AWS assumed arn:aws:sts::123456789012:assumed-role/flow-diagnose/flow-verify-1',
      ),
    ).toBeInTheDocument();
  });

  it('shows why AWS refused the role', async () => {
    answerFetch({
      [VERIFY_ROUTE]: buildAwsOidcVerifyResult({
        ok: false,
        assumed_role_arn: null,
        failure: 'trust_policy',
        message: "The role's trust policy rejected subject verify:integration:9.",
      }),
    });
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Verify prod-diagnose' }));

    expect(
      await within(panel).findByText("The role's trust policy rejected subject verify:integration:9."),
    ).toBeInTheDocument();
  });

  it('adds a role, and keeps the form open with the reason when it is refused', async () => {
    const panel = openPanel(buildAwsOidcConnection({ roles: [] }));
    expect(within(panel).getByText(/No roles yet/)).toBeInTheDocument();

    await userEvent.click(within(panel).getByRole('button', { name: 'Add role' }));
    await userEvent.type(within(panel).getByLabelText('Name'), 'prod-read');
    await userEvent.type(within(panel).getByLabelText('Role ARN'), 'arn:aws:iam::123456789012:role/read');
    await userEvent.type(within(panel).getByLabelText('Region'), 'us-east-1');
    const duration = within(panel).getByLabelText('Session duration (seconds)');
    await userEvent.clear(duration);
    await userEvent.type(duration, '1800');
    await userEvent.click(within(panel).getByRole('button', { name: 'Add role' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/3/cloud_access/aws_roles',
      {
        aws_oidc_role: {
          name: 'prod-read',
          role_arn: 'arn:aws:iam::123456789012:role/read',
          region: 'us-east-1',
          session_duration_seconds: 1800,
        },
      },
      expect.objectContaining({ preserveScroll: true }),
    );
    const options = vi.mocked(router.post).mock.lastCall?.[2] as {
      onError?: (errors: Record<string, string>) => void;
      onFinish?: () => void;
    };
    act(() => {
      options.onError?.({ roleArn: 'Role arn must be an IAM role ARN' });
      options.onFinish?.();
    });
    expect(within(panel).getByText('Role arn must be an IAM role ARN')).toBeInTheDocument();
    expect(within(panel).getByLabelText('Name')).toHaveValue('prod-read');
  });

  it('edits a role in place', async () => {
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Edit prod-diagnose' }));
    const region = within(panel).getByLabelText('Region');
    await userEvent.clear(region);
    await userEvent.type(region, 'eu-central-1');
    await userEvent.click(within(panel).getByRole('button', { name: 'Save role' }));

    expect(router.patch).toHaveBeenCalledWith(
      '/company/projects/3/cloud_access/aws_roles/1',
      {
        aws_oidc_role: {
          name: 'prod-diagnose',
          role_arn: 'arn:aws:iam::123456789012:role/flow-diagnose',
          region: 'eu-central-1',
          session_duration_seconds: 3600,
        },
      },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('asks before deleting a role', async () => {
    const panel = openPanel();

    await userEvent.click(within(panel).getByRole('button', { name: 'Delete prod-diagnose' }));
    const confirm = await screen.findByRole('dialog', { name: 'Delete role' });
    await userEvent.click(within(confirm).getByRole('button', { name: 'Delete' }));

    expect(router.delete).toHaveBeenCalledWith('/company/projects/3/cloud_access/aws_roles/1', {
      preserveScroll: true,
    });
  });

  it('generates a trust policy for every workflow of the project, and for picked ones when asked', async () => {
    const panel = openPanel();
    const subjects = () =>
      JSON.parse(within(panel).getByLabelText('Trust policy').textContent ?? '').Statement[0].Condition.StringLike[
        'flow.example.com/oidc/9fK2abc:sub'
      ];

    expect(subjects()).toEqual(['workflow:*', 'verify:integration:9']);
    expect(within(panel).queryByRole('combobox', { name: 'Workflows' })).not.toBeInTheDocument();

    await userEvent.click(within(panel).getByRole('checkbox', { name: /Only specific workflows/ }));
    await userEvent.click(within(panel).getByRole('combobox', { name: 'Workflows' }));
    await userEvent.click(await screen.findByRole('option', { name: 'Prod diagnosis' }));
    await userEvent.click(within(panel).getByRole('checkbox', { name: /Allow draft test runs/ }));

    const policy = JSON.parse(within(panel).getByLabelText('Trust policy').textContent ?? '');
    expect(policy.Statement[0].Principal.Federated).toBe(
      'arn:aws:iam::123456789012:oidc-provider/flow.example.com/oidc/9fK2abc',
    );
    expect(policy.Statement[0].Condition.StringLike['flow.example.com/oidc/9fK2abc:sub']).toEqual([
      'workflow:12:step:*',
      'draft:workflow:12:step:*',
      'verify:integration:9',
    ]);
    expect(within(panel).getByRole('button', { name: 'Copy policy' })).toBeInTheDocument();
  });

  it('generates a policy for a role not added yet from its account ID', async () => {
    const panel = openPanel(buildAwsOidcConnection({ roles: [] }));

    expect(within(panel).queryByLabelText('Trust policy')).not.toBeInTheDocument();
    await userEvent.type(within(panel).getByLabelText('AWS account ID'), '210987654321');

    expect(within(panel).getByLabelText('Trust policy')).toHaveTextContent(
      'arn:aws:iam::210987654321:oidc-provider/flow.example.com/oidc/9fK2abc',
    );
  });

  it("says the trust policy only lets steps become the role, and how to attach the role's permissions", () => {
    const panel = openPanel(
      buildAwsOidcConnection({
        roles: [buildAwsOidcRole({ roleArn: 'arn:aws-us-gov:iam::123456789012:role/team/flow-diagnose' })],
      }),
    );

    expect(within(panel).getByText('What the role can do')).toBeInTheDocument();
    expect(within(panel).getByText(/The trust policy only lets steps become the role/)).toBeInTheDocument();
    expect(within(panel).getByLabelText('Permission command for prod-diagnose')).toHaveTextContent(
      'aws iam attach-role-policy --role-name flow-diagnose \\ --policy-arn arn:aws-us-gov:iam::aws:policy/ReadOnlyAccess',
    );
    expect(within(panel).getByText(/ReadOnlyAccess is an example/)).toBeInTheDocument();
    expect(
      within(panel).getByRole('button', { name: 'Copy permission command for prod-diagnose' }),
    ).toBeInTheDocument();
  });

  it('shows the permission command with a placeholder for a role not added yet', () => {
    const panel = openPanel(buildAwsOidcConnection({ roles: [] }));

    expect(within(panel).getByLabelText('Permission command for the new role')).toHaveTextContent(
      'aws iam attach-role-policy --role-name <ROLE_NAME> \\ --policy-arn arn:aws:iam::aws:policy/ReadOnlyAccess',
    );
  });

  it('lists the last uses of the roles', () => {
    const panel = openPanel(buildAwsOidcConnection({ activity: [buildAwsOidcActivity()] }));

    const row = within(panel).getByRole('row', { name: /Prod diagnosis · Diagnose/ });
    expect(within(row).getByRole('link', { name: '#501' })).toHaveAttribute(
      'href',
      '/company/projects/3/workflow_runs/501',
    );
    expect(within(row).getByText('Ada')).toBeInTheDocument();
  });

  it('is read-only for someone who cannot manage it', () => {
    const panel = openPanel(buildAwsOidcConnection(), false);

    expect(within(panel).getByRole('row', { name: /prod-diagnose/ })).toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Add role' })).not.toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Verify prod-diagnose' })).not.toBeInTheDocument();
    expect(within(panel).queryByRole('button', { name: 'Delete prod-diagnose' })).not.toBeInTheDocument();
    expect(within(panel).getByLabelText('Trust policy')).toBeInTheDocument();
  });
});
