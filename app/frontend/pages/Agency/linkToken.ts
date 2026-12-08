/** The signed token a mailed link ends with: `/agency_invitations/<token>` → `<token>`. */
export const linkToken = (url: string) => url.split(/[?#]/)[0].split('/').pop() ?? '';
