import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { describe, expect, it } from 'vitest';

import { buildTemplateDetail } from 'test/factories/template';
import { renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import InstallPage from './InstallPage';

const plan = (overrides: Record<string, unknown> = {}) => ({
  target: 'new_project',
  projectName: 'Dev team SDLC',
  digest: 'digest-1',
  resolved: true,
  items: [{ section: 'agents', key: 'architect', name: 'architect', action: 'create', installName: 'architect' }],
  boardAction: 'create',
  boards: [{ key: 'DEV', name: 'Dev Team', columns: ['backlog', 'done'], errors: [] }],
  projectBoards: [],
  columns: [
    { key: 'backlog', name: 'Backlog', action: 'create' },
    { key: 'done', name: 'Done', action: 'create' },
  ],
  workflowConflicts: [],
  warnings: [],
  checklist: [{ kind: 'secret', ref: 'secret:SENTRY_TOKEN' }],
  ...overrides,
});

const props = (overrides: Record<string, unknown> = {}) => ({
  template: buildTemplateDetail({
    requires: { integrations: [], repositories: [], secrets: [{ name: 'SENTRY_TOKEN', promptAtInstall: true }] },
  }),
  idempotencyKey: 'key-1',
  companyName: 'Acme',
  projects: [],
  selection: { projectId: null, projectName: null, inputs: [], resolutions: [], boards: [], workflowChoice: [] },
  plan: plan(),
  error: null,
  ...overrides,
});

describe('Templates/InstallPage', () => {
  it('installs a project template as a new project with the typed inputs, secrets and the confirmed plan', async () => {
    renderAuthedPage(<InstallPage />, { props: props() });

    expect(screen.getByText('Creates the board Dev Team (DEV).')).toBeInTheDocument();
    await userEvent.clear(screen.getByRole('textbox', { name: 'Default branch' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Default branch' }), 'trunk');
    await userEvent.type(screen.getByLabelText(/SENTRY_TOKEN/), 'tok-1');
    await userEvent.click(screen.getByRole('button', { name: 'Install' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/template_installs',
      expect.objectContaining({
        slug: 'dev-team-sdlc',
        inputs: { default_branch: 'trunk' },
        secrets: { SENTRY_TOKEN: 'tok-1' },
        digest: 'digest-1',
        idempotency_key: 'key-1',
      }),
      expect.anything(),
    );
  });

  it('holds the install until every conflict is resolved, and re-plans with the chosen resolution', async () => {
    renderAuthedPage(<InstallPage />, {
      props: props({
        template: buildTemplateDetail({ kind: 'workflow' }),
        projects: [{ id: 7, name: 'Payments' }],
        selection: { projectId: 7, projectName: null, inputs: [], resolutions: [], boards: [], workflowChoice: [] },
        plan: plan({
          target: 'existing_project',
          resolved: false,
          items: [{ section: 'agents', key: 'architect', name: 'architect', action: 'conflict', existingId: 3 }],
        }),
      }),
    });

    expect(screen.getByRole('button', { name: 'Resolve the conflicts first' })).toBeDisabled();
    expect(screen.getByText('A different architect already exists in this project.')).toBeInTheDocument();

    await userEvent.click(screen.getByText('Install as copy'));

    expect(router.get).toHaveBeenCalledWith(
      '/company/template_installs/new',
      expect.objectContaining({ project_id: 7, resolutions: { 'agents.architect': 'copy' } }),
      expect.anything(),
    );
  });

  describe('into a project that has boards', () => {
    const boardsPlan = (overrides: Record<string, unknown> = {}) =>
      plan({
        target: 'existing_project',
        boardAction: 'choose',
        boards: [
          { key: 'DEV', name: 'Dev', columns: ['ready_for_dev', 'ready_for_qa'], errors: [] },
          { key: 'QA', name: 'QA', columns: ['ready_for_qa', 'testing', 'done'], errors: [] },
        ],
        projectBoards: [
          { key: 'QA', name: 'QA' },
          { key: 'OPS', name: 'Ops' },
        ],
        columns: [
          { key: 'ready_for_dev', name: 'Ready for dev', action: 'create' },
          { key: 'ready_for_qa', name: 'Ready for QA', action: 'reuse', existingId: 11 },
          { key: 'testing', name: 'Testing', action: 'create' },
          { key: 'done', name: 'Done', action: 'reuse', existingId: 12 },
        ],
        ...overrides,
      });

    const intoProject = (planOverrides: Record<string, unknown> = {}, selection: Record<string, unknown> = {}) =>
      props({
        template: buildTemplateDetail({ requires: { integrations: [], repositories: [], secrets: [] } }),
        projects: [{ id: 7, name: 'Payments' }],
        selection: {
          projectId: 7,
          projectName: null,
          inputs: [],
          resolutions: [],
          boards: [],
          workflowChoice: [],
          ...selection,
        },
        plan: boardsPlan(planOverrides),
      });

    const boardGroup = (name: string) => screen.getByRole('radiogroup', { name });

    it('holds the install until every template board has a choice, then sends the choices', async () => {
      renderAuthedPage(<InstallPage />, { props: intoProject() });

      expect(screen.getByRole('button', { name: 'Choose where each board goes first' })).toBeDisabled();
      expect(
        screen.getByText('Ready for QA and Done already exist in this project and will be shared.'),
      ).toBeInTheDocument();
      expect(within(boardGroup('Dev (DEV)')).getByRole('radio', { name: 'New board' })).not.toBeChecked();

      await userEvent.click(within(boardGroup('Dev (DEV)')).getByRole('radio', { name: 'New board' }));
      expect(screen.getByRole('button', { name: 'Choose where each board goes first' })).toBeDisabled();
      await userEvent.click(within(boardGroup('QA (QA)')).getByRole('radio', { name: 'Merge into Ops' }));
      await userEvent.click(screen.getByRole('button', { name: 'Install' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/template_installs',
        expect.objectContaining({
          project_id: 7,
          boards: { DEV: { action: 'new', name: 'Dev', key: 'DEV' }, QA: { action: 'merge', target_board: 'OPS' } },
          workflow_choice: {},
        }),
        expect.anything(),
      );
    });

    it('asks for another name and key when the project already uses the template board’s', async () => {
      renderAuthedPage(<InstallPage />, {
        props: intoProject({}, { boards: [{ board: 'DEV', action: 'merge', targetBoard: 'OPS' }] }),
      });

      await userEvent.click(within(boardGroup('QA (QA)')).getByRole('radio', { name: 'New board' }));

      expect(screen.getByText('QA already exists. Pick another name.')).toBeInTheDocument();
      expect(screen.getByText('QA is already used by QA.')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Fix the board names and keys first' })).toBeDisabled();

      await userEvent.clear(screen.getByRole('textbox', { name: 'Key' }));
      await userEvent.type(screen.getByRole('textbox', { name: 'Key' }), 'qa2');
      await userEvent.clear(screen.getByRole('textbox', { name: 'Board name' }));
      await userEvent.type(screen.getByRole('textbox', { name: 'Board name' }), 'QA two');
      await userEvent.click(screen.getByRole('button', { name: 'Install' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/template_installs',
        expect.objectContaining({
          boards: { DEV: { action: 'merge', target_board: 'OPS' }, QA: { action: 'new', name: 'QA two', key: 'QA2' } },
        }),
        expect.anything(),
      );
    });

    it('derives a free key from a new name until the key is typed', async () => {
      renderAuthedPage(<InstallPage />, { props: intoProject() });

      await userEvent.click(within(boardGroup('QA (QA)')).getByRole('radio', { name: 'New board' }));
      await userEvent.clear(screen.getByRole('textbox', { name: 'Board name' }));
      await userEvent.type(screen.getByRole('textbox', { name: 'Board name' }), 'Quality');

      expect(screen.getByRole('textbox', { name: 'Key' })).toHaveValue('QUA');
    });

    it('asks which workflow a shared column keeps when it already runs another', async () => {
      renderAuthedPage(<InstallPage />, {
        props: intoProject(
          {
            workflowConflicts: [
              {
                column: 'ready_for_qa',
                columnName: 'Ready for QA',
                projectWorkflow: { id: 4, name: 'Release check' },
                templateWorkflow: 'QA smoke test',
              },
            ],
          },
          {
            boards: [
              { board: 'DEV', action: 'merge', targetBoard: 'OPS' },
              { board: 'QA', action: 'merge', targetBoard: 'QA' },
            ],
          },
        ),
      });

      expect(screen.getByRole('button', { name: "Choose each shared column's workflow first" })).toBeDisabled();

      const question = screen.getByRole('radiogroup', {
        name: 'Ready for QA runs Release check. Keep it, or use QA smoke test?',
      });
      await userEvent.click(within(question).getByRole('radio', { name: 'Keep Release check' }));
      await userEvent.click(screen.getByRole('button', { name: 'Install' }));

      expect(router.post).toHaveBeenCalledWith(
        '/company/template_installs',
        expect.objectContaining({
          boards: { DEV: { action: 'merge', target_board: 'OPS' }, QA: { action: 'merge', target_board: 'QA' } },
          workflow_choice: { ready_for_qa: 'project' },
        }),
        expect.anything(),
      );
    });
  });

  it('holds the install until every required setting is filled in', async () => {
    renderAuthedPage(<InstallPage />, {
      props: props({
        template: buildTemplateDetail({
          inputs: [{ key: 'staging_url', label: 'Staging URL', type: 'string', required: true }],
          requires: { integrations: [], repositories: [], secrets: [] },
        }),
      }),
    });

    expect(screen.getByRole('button', { name: 'Fill in the required settings first' })).toBeDisabled();

    await userEvent.type(screen.getByRole('textbox', { name: /Staging URL/ }), 'https://staging.example.com');
    await userEvent.click(screen.getByRole('button', { name: 'Install' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/template_installs',
      expect.objectContaining({ inputs: { staging_url: 'https://staging.example.com' } }),
      expect.anything(),
    );
  });

  it('says the new project gets interactive pages when its steps publish them', () => {
    renderAuthedPage(<InstallPage />, { props: props({ plan: plan({ pages: 'enable' }) }) });

    expect(
      screen.getByText('Interactive pages are turned on in the new project, so its steps can publish pages.'),
    ).toBeInTheDocument();
  });

  it('explains why a template cannot be installed and offers no install button', () => {
    renderAuthedPage(<InstallPage />, { props: props({ plan: null, error: 'This template has been withdrawn' }) });

    expect(screen.getByText('This template has been withdrawn')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: 'Install' })).not.toBeInTheDocument();
  });
});
