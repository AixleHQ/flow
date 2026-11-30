import '@testing-library/jest-dom/vitest';
import { describe, expect, it } from 'vitest';

import { makeFormStub, renderPage, screen, userEvent } from 'test/renderPage';

import AdminLoginPage from './AdminLoginPage';

describe('AdminLoginPage', () => {
  it('asks for an address, a password and an authentication code on one screen', () => {
    renderPage(<AdminLoginPage />);

    expect(screen.getByLabelText('Email')).toBeInTheDocument();
    expect(screen.getByLabelText('Password')).toBeInTheDocument();
    expect(screen.getByLabelText('Authentication code')).toBeInTheDocument();
  });

  it('posts all three to /admin/login', async () => {
    const form = makeFormStub({ email: 'admin@operator.example', password: 'secret', code: '123 456' });
    renderPage(<AdminLoginPage />, { form });

    await userEvent.click(screen.getByRole('button', { name: 'Sign in' }));

    expect(form.post).toHaveBeenCalledWith('/admin/login');
  });

  it('refuses to post without a password', async () => {
    const form = makeFormStub({ email: 'admin@operator.example', password: '', code: '123456' });
    renderPage(<AdminLoginPage />, { form });

    await userEvent.click(screen.getByRole('button', { name: 'Sign in' }));

    expect(await screen.findByText('Password is required')).toBeInTheDocument();
    expect(form.post).not.toHaveBeenCalled();
  });

  it('refuses to post without a six-digit code', async () => {
    const form = makeFormStub({ email: 'admin@operator.example', password: 'secret', code: '12345' });
    renderPage(<AdminLoginPage />, { form });

    await userEvent.click(screen.getByRole('button', { name: 'Sign in' }));

    expect(await screen.findByText('Enter the 6-digit code from your authenticator app')).toBeInTheDocument();
    expect(form.post).not.toHaveBeenCalled();
  });

  it('shows the refusal the server sends back', () => {
    const form = makeFormStub({ email: 'admin@operator.example', password: '', code: '' });
    form.errors = { code: 'Email, password or code is incorrect' };
    renderPage(<AdminLoginPage />, { form });

    expect(screen.getByText('Email, password or code is incorrect')).toBeInTheDocument();
  });
});
