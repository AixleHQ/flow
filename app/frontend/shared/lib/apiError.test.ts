import { describe, expect, it } from 'vitest';

import { errorCode, errorDetails, errorMessage } from 'shared/lib/apiError';

describe('errorMessage', () => {
  it('reads the message', () => {
    expect(errorMessage({ code: 'not_found', message: 'Record not found' })).toBe('Record not found');
  });

  it('is null when the body says nothing a person can read', () => {
    expect(errorMessage({ error: 'Cannot delete active session' })).toBeNull();
    expect(errorMessage({ message: '' })).toBeNull();
    expect(errorMessage('Bad Gateway')).toBeNull();
    expect(errorMessage(null)).toBeNull();
    expect(errorMessage(['a'])).toBeNull();
  });
});

describe('errorCode and errorDetails', () => {
  it('read their fields', () => {
    const body = { code: 'folder_not_empty', message: 'x', details: { itemCount: 3 } };

    expect(errorCode(body)).toBe('folder_not_empty');
    expect(errorDetails(body)).toEqual({ itemCount: 3 });
  });

  it('are undefined when the body does not have them', () => {
    expect(errorCode({ error: 'x' })).toBeUndefined();
    expect(errorDetails({ error: 'x' })).toBeUndefined();
    expect(errorDetails({ details: 'x' })).toBeUndefined();
    expect(errorCode(undefined)).toBeUndefined();
  });
});
