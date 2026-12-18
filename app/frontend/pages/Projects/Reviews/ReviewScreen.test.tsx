import '@testing-library/jest-dom/vitest';
import { router } from '@inertiajs/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import { buildPageReview, buildPageReviewSubmission } from 'test/factories/page';
import { buildProject } from 'test/factories/project';
import { fireEvent, renderAuthedPage, screen, userEvent, within } from 'test/renderPage';

import ReviewScreen from './ReviewScreen';

const project = buildProject({ id: 7, name: 'Apollo' });
const canvasOrigin = 'https://abc123def456-c.pages.test';
const canvasUrl = `${canvasOrigin}/v/2/1767225600.sig/index.html`;
const FRAME_TITLE = 'Pricing page draft — page under review';

const renderReview = (props: Record<string, unknown> = {}) =>
  renderAuthedPage(<ReviewScreen />, {
    props: {
      project,
      projectPermissions: { canExecute: true, canManage: false },
      review: buildPageReview(),
      submissions: [],
      earlier: [],
      canvasUrl,
      canvasVersion: 2,
      canvasOrigin,
      documents: [],
      pageId: 31,
      canClose: true,
      cableStream: 'signed-stream',
      ...props,
    },
  });

const frameWindow = () => (screen.getByTitle(/ under review$/) as HTMLIFrameElement).contentWindow;

const fromCanvas = (
  data: unknown,
  { origin = canvasOrigin, source = frameWindow() as MessageEventSource | null } = {},
) => fireEvent(window, new MessageEvent('message', { data, origin, source }));

const comment = {
  type: 'flow:canvas',
  kind: 'comment',
  label: 'change',
  text: 'Make the price bigger',
  anchor: { selector: '#price', flow_id: 'price', quote: '$49' },
};

describe('Projects/Reviews/ReviewScreen', () => {
  beforeEach(() => localStorage.clear());

  it('ignores a message from another origin or another window', () => {
    renderReview();

    fromCanvas(comment, { origin: 'https://evil.test' });
    fromCanvas(comment, { source: window });
    fromCanvas({ ...comment, type: 'flow:review' });

    expect(screen.queryByDisplayValue('Make the price bigger')).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Submit review' })).toBeDisabled();
  });

  it('holds a comment from its own canvas as a pending note, sending nothing by itself', () => {
    renderReview();

    fromCanvas(comment);

    const notes = screen.getByRole('list', { name: 'Your notes' });
    expect(within(notes).getByDisplayValue('Make the price bigger')).toBeInTheDocument();
    expect(within(notes).getByText('“$49”')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Submit review (1 note)' })).toBeEnabled();
    expect(router.post).not.toHaveBeenCalled();
  });

  it('submits the verdict, the note and every pending note with snake_case anchors', async () => {
    renderReview();

    fromCanvas(comment);
    fromCanvas({ type: 'flow:canvas', kind: 'choose', option: 'Plan B' });
    fromCanvas({ ...comment, label: 'love' });
    await userEvent.click(screen.getByRole('button', { name: 'Needs changes' }));
    await userEvent.type(screen.getByRole('textbox', { name: 'Overall note' }), 'Close, but not yet');
    await userEvent.click(screen.getByRole('button', { name: 'Submit review (2 notes)' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/reviews/71/submit',
      {
        verdict: 'needs_changes',
        note: 'Close, but not yet',
        notes: [
          {
            label: 'change',
            text: 'Make the price bigger',
            anchor: { selector: '#price', flow_id: 'price', quote: '$49' },
          },
          { label: 'like', text: 'Chose: Plan B', anchor: null },
        ],
        page_version: 2,
      },
      expect.objectContaining({ preserveScroll: true }),
    );
  });

  it('says so when the page has moved on since the review was opened, and each feedback names its version', async () => {
    renderReview({
      review: buildPageReview({ pageVersion: 1 }),
      submissions: [buildPageReviewSubmission({ pageVersion: 1, note: 'Looked at the first draft' })],
    });

    expect(screen.getByText('opened on version 1 · showing version 2')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('tab', { name: /Submitted/ }));
    expect(
      within(screen.getByRole('listitem', { name: 'Feedback from Olga' })).getByText(/on version 1/),
    ).toBeInTheDocument();
  });

  it('keeps the notes when the server refuses the review, and clears them once it is taken', async () => {
    const answerSubmit = (flash: Record<string, string>) =>
      vi.mocked(router.post).mockImplementationOnce((_url, _data, options) => {
        options?.onSuccess?.({ props: { flash } } as never);
        options?.onFinish?.({} as never);
      });
    renderReview();
    fromCanvas(comment);

    answerSubmit({ alert: 'This review is closed' });
    await userEvent.click(screen.getByRole('button', { name: 'Submit review (1 note)' }));
    expect(screen.getByDisplayValue('Make the price bigger')).toBeInTheDocument();

    answerSubmit({ notice: 'Review submitted' });
    await userEvent.click(screen.getByRole('button', { name: 'Submit review (1 note)' }));
    expect(screen.queryByDisplayValue('Make the price bigger')).not.toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Submit review' })).toBeDisabled();
    expect(screen.getByRole('tab', { name: /Submitted/ })).toHaveAttribute('aria-selected', 'true');
  });

  it('keeps the unsent notes and note through a reload, and forgets them once the review is taken', async () => {
    const { unmount } = renderReview();
    fromCanvas(comment);
    await userEvent.type(screen.getByRole('textbox', { name: 'Overall note' }), 'Close, but not yet');
    unmount();

    renderReview();
    expect(screen.getByDisplayValue('Make the price bigger')).toBeInTheDocument();
    expect(screen.getByRole('textbox', { name: 'Overall note' })).toHaveValue('Close, but not yet');

    vi.mocked(router.post).mockImplementationOnce((_url, _data, options) => {
      options?.onSuccess?.({ props: { flash: { notice: 'Review submitted' } } } as never);
      options?.onFinish?.({} as never);
    });
    await userEvent.click(screen.getByRole('button', { name: 'Submit review (1 note)' }));
    expect(localStorage.length).toBe(0);
  });

  it('drops a saved draft once the review is closed', () => {
    const draft = { notes: [{ label: 'change', text: 'Make the price bigger', anchor: null }], note: '' };
    localStorage.setItem('flow:review-draft:1:71', JSON.stringify(draft));

    renderReview({ review: buildPageReview({ state: 'completed', verdict: 'approved' }) });

    expect(screen.queryByDisplayValue('Make the price bigger')).not.toBeInTheDocument();
    expect(localStorage.getItem('flow:review-draft:1:71')).toBeNull();
  });

  it('lets the member edit or remove a pending note before submitting', async () => {
    renderReview();

    fromCanvas(comment);
    fromCanvas({ type: 'flow:canvas', kind: 'send', text: 'Use the blue theme' });
    await userEvent.click(screen.getByRole('button', { name: 'Remove note 2' }));
    await userEvent.selectOptions(screen.getByRole('combobox', { name: 'Kind of note 1' }), 'question');
    const text = screen.getByRole('textbox', { name: 'Note 1' });
    await userEvent.clear(text);

    expect(screen.getByText('Say what to change or ask')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Submit review (1 note)' })).toBeDisabled();

    await userEvent.type(text, 'Why $49?');
    await userEvent.click(screen.getByRole('button', { name: 'Submit review (1 note)' }));

    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/reviews/71/submit',
      expect.objectContaining({
        notes: [
          { label: 'question', text: 'Why $49?', anchor: { selector: '#price', flow_id: 'price', quote: '$49' } },
        ],
      }),
      expect.anything(),
    );
  });

  it('turns on comment mode when the canvas loads and highlights a note’s place on click', async () => {
    renderReview();
    const target = frameWindow() as Window;
    const postMessage = vi.spyOn(target, 'postMessage').mockImplementation(() => {});

    fireEvent.load(screen.getByTitle(FRAME_TITLE));
    expect(postMessage).toHaveBeenCalledWith({ type: 'flow:comment-mode', on: true }, canvasOrigin);

    fromCanvas(comment);
    await userEvent.click(screen.getByRole('button', { name: 'Show note 1 on the page' }));
    expect(postMessage).toHaveBeenCalledWith(
      { type: 'flow:highlight', anchor: { selector: '#price', flow_id: 'price', quote: '$49' } },
      canvasOrigin,
    );
  });

  it('shows a document of the page, places a note on it, and opens it again to highlight that note', async () => {
    const reportUrl = `${canvasOrigin}/v/2/1767225600.sig/documents/report.docx?view=document`;
    renderReview({
      documents: [{ path: 'documents/report.docx', name: 'report.docx', kind: 'docx', url: reportUrl }],
    });
    const frame = () => screen.getByTitle(/ under review$/) as HTMLIFrameElement;

    await userEvent.click(screen.getByRole('combobox', { name: 'Show' }));
    await userEvent.click(screen.getByRole('option', { name: 'report.docx' }));
    expect(frame()).toHaveAttribute('src', reportUrl);
    expect(frame()).toHaveAttribute('title', 'report.docx — document under review');

    fromCanvas(comment);
    expect(screen.getByText('report.docx: “$49”')).toBeInTheDocument();

    await userEvent.click(screen.getByRole('combobox', { name: 'Show' }));
    expect(screen.getByRole('option', { name: 'report.docx · 1 note' })).toBeInTheDocument();
    await userEvent.click(screen.getByRole('option', { name: 'Page' }));
    expect(frame()).toHaveAttribute('src', canvasUrl);

    await userEvent.click(screen.getByRole('button', { name: 'Show note 1 on the page' }));
    expect(frame()).toHaveAttribute('src', reportUrl);
    const postMessage = vi.spyOn(frame().contentWindow as Window, 'postMessage').mockImplementation(() => {});
    fireEvent.load(frame());
    expect(postMessage).toHaveBeenCalledWith(
      { type: 'flow:documents', files: ['documents/report.docx'], open: true },
      canvasOrigin,
    );
    expect(postMessage).toHaveBeenCalledWith(
      { type: 'flow:highlight', anchor: { ...comment.anchor, file: 'documents/report.docx' } },
      canvasOrigin,
    );

    await userEvent.click(screen.getByRole('button', { name: 'Submit review (1 note)' }));
    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/reviews/71/submit',
      expect.objectContaining({
        notes: [expect.objectContaining({ anchor: expect.objectContaining({ file: 'documents/report.docx' }) })],
      }),
      expect.anything(),
    );
  });

  it('shows the place of a submitted note on a document, opening that document', async () => {
    const reportUrl = `${canvasOrigin}/v/2/1767225600.sig/documents/report.docx?view=document`;
    renderReview({
      documents: [{ path: 'documents/report.docx', name: 'report.docx', kind: 'docx', url: reportUrl }],
      submissions: [
        buildPageReviewSubmission({
          reviewerName: 'Pat',
          notes: [
            {
              label: 'question',
              text: 'Which week?',
              anchor: { flowId: 'page-2', quote: '12', file: 'documents/report.docx' },
            },
          ],
        }),
      ],
    });
    const frame = () => screen.getByTitle(/ under review$/) as HTMLIFrameElement;

    await userEvent.click(screen.getByRole('tab', { name: /Submitted/ }));
    await userEvent.click(screen.getByRole('button', { name: 'Show report.docx: “12” on the page' }));

    expect(frame()).toHaveAttribute('src', reportUrl);
    const postMessage = vi.spyOn(frame().contentWindow as Window, 'postMessage').mockImplementation(() => {});
    fireEvent.load(frame());
    expect(postMessage).toHaveBeenCalledWith(
      { type: 'flow:highlight', anchor: { flow_id: 'page-2', quote: '12', file: 'documents/report.docx' } },
      canvasOrigin,
    );
  });

  it('says where each verdict sends the task when the review names a column', () => {
    renderReview({ review: buildPageReview({ onPass: 'Design' }) });

    expect(
      screen.getByText(
        /A member's verdict closes this review: Looks good moves task #12 to Design, Needs changes runs its column again\. Notes alone do not\./,
      ),
    ).toBeInTheDocument();
  });

  it('takes a verdict as optional: a chosen one says where the task goes, a second click takes it back', async () => {
    renderReview({ review: buildPageReview({ onPass: 'Done', onFail: 'In Progress' }) });
    fromCanvas(comment);

    const good = screen.getByRole('button', { name: 'Looks good' });
    await userEvent.click(good);
    expect(good).toHaveAttribute('aria-pressed', 'true');
    expect(screen.getByText('Closes this review and moves task #12 to Done.')).toBeInTheDocument();

    await userEvent.click(good);
    expect(good).toHaveAttribute('aria-pressed', 'false');
    await userEvent.click(screen.getByRole('button', { name: 'Submit review (1 note)' }));
    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/reviews/71/submit',
      expect.objectContaining({ verdict: 'none' }),
      expect.anything(),
    );
  });

  it('explains that a member verdict closes a review that holds a task', () => {
    renderReview();

    expect(screen.getAllByText('Holds task #12').length).toBeGreaterThan(0);
    expect(
      screen.getByText(
        /A member's verdict closes this review and runs the workflow of task #12 again\. Notes alone do not\./,
      ),
    ).toBeInTheDocument();
  });

  it('says who asked and who decides: any member on an automatic step, any reviewer on an interactive session', async () => {
    const { unmount } = renderReview();
    await userEvent.click(screen.getByRole('button', { name: 'Review details' }));
    expect(screen.getByText(/asked by Dana Kim · any member decides/)).toBeInTheDocument();
    unmount();

    renderReview({ review: buildPageReview({ mode: 'interactive', gated: false, boardTaskNumber: null }) });
    await userEvent.click(screen.getByRole('button', { name: 'Review details' }));
    expect(screen.getByText(/asked by Dana Kim · any reviewer decides/)).toBeInTheDocument();
    expect(screen.getByText(/The first verdict closes the review, yours or anyone's on the page/)).toBeInTheDocument();
  });

  it("accepts a visitor's verdict; a member's own verdict and feedback without one offer nothing to accept", async () => {
    renderReview({
      submissions: [
        buildPageReviewSubmission({
          id: 90,
          reviewerName: 'Pat',
          verified: false,
          verdict: 'needs_changes',
          via: 'page',
        }),
        buildPageReviewSubmission({ id: 91, reviewerName: 'Lee', verified: false, verdict: 'none', via: 'page' }),
        buildPageReviewSubmission({ id: 92, reviewerName: 'Olga', verified: true, verdict: 'looks_good' }),
      ],
    });

    await userEvent.click(screen.getByRole('tab', { name: /Submitted/ }));
    expect(screen.getAllByRole('button', { name: 'Accept verdict' })).toHaveLength(1);
    const pat = screen.getByRole('listitem', { name: 'Feedback from Pat' });
    await userEvent.click(within(pat).getByRole('button', { name: 'Accept verdict' }));
    expect(router.post).toHaveBeenCalledWith(
      '/company/projects/7/reviews/71/accept',
      { submission_id: 90 },
      expect.anything(),
    );
  });

  it('offers no Accept verdict on a review a verdict does not close', () => {
    renderReview({
      canClose: false,
      submissions: [buildPageReviewSubmission({ reviewerName: 'Pat', verified: false, verdict: 'looks_good' })],
    });

    expect(screen.queryByRole('button', { name: 'Accept verdict' })).not.toBeInTheDocument();
  });

  it('shows a completed review read-only, with its feedback, earlier reviews and Open again', async () => {
    renderReview({
      review: buildPageReview({ state: 'completed', verdict: 'approved', closedByName: 'Olga', submissionsCount: 1 }),
      canClose: false,
      submissions: [buildPageReviewSubmission({ reviewerName: 'Olga', verdict: 'looks_good', note: 'Ship it' })],
      earlier: [buildPageReview({ id: 70, pageVersion: 1, state: 'completed', verdict: 'changes_requested' })],
    });

    expect(screen.queryByRole('region', { name: 'Your review' })).not.toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /Submit review/ })).not.toBeInTheDocument();
    fromCanvas(comment);
    expect(screen.queryByDisplayValue('Make the price bigger')).not.toBeInTheDocument();

    const feedback = screen.getByRole('listitem', { name: 'Feedback from Olga' });
    expect(within(feedback).getByText('Ship it')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('tab', { name: 'History' }));
    expect(screen.getByRole('link', { name: /Version 1,/ })).toHaveAttribute('href', '/company/projects/7/reviews/70');

    await userEvent.click(screen.getByRole('button', { name: 'Open again' }));
    expect(router.post).toHaveBeenCalledWith('/company/projects/7/reviews/71/reopen');
  });

  it('shows how far each feedback got to the session that asked', async () => {
    renderReview({
      review: buildPageReview({ mode: 'interactive', gated: false }),
      submissions: [
        buildPageReviewSubmission({
          id: 1,
          reviewerName: 'Olga',
          delivery: 'delivered',
          deliveredAt: '2026-12-09T17:51:00Z',
        }),
        buildPageReviewSubmission({ id: 2, reviewerName: 'Pat', delivery: 'waiting' }),
        buildPageReviewSubmission({ id: 3, reviewerName: 'Sam', delivery: 'undeliverable' }),
        buildPageReviewSubmission({ id: 4, reviewerName: 'Lee', delivery: null }),
      ],
    });

    await userEvent.click(screen.getByRole('tab', { name: /Submitted/ }));
    const line = (name: string) => screen.getByRole('listitem', { name: `Feedback from ${name}` });
    expect(within(line('Olga')).getByText(/^Reached the session/)).toBeInTheDocument();
    expect(within(line('Pat')).getByText('Waiting to reach the session')).toBeInTheDocument();
    expect(within(line('Sam')).getByText('Not delivered: the session that asked has ended')).toBeInTheDocument();
    expect(within(line('Lee')).queryByText(/session/)).not.toBeInTheDocument();
  });

  it('says a review was closed because the session that asked ended', async () => {
    renderReview({
      review: buildPageReview({ mode: 'interactive', gated: false, state: 'completed', closedReason: 'session_ended' }),
      canClose: false,
    });

    await userEvent.click(screen.getByRole('button', { name: 'Review details' }));
    expect(screen.getByText('Closed when the session that asked ended')).toBeInTheDocument();
  });
});
