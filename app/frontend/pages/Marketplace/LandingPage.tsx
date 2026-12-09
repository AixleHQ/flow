import { Head, usePage } from '@inertiajs/react';
import { Anchor, Button, Paper, Stack, Text, Title } from '@mantine/core';

import { loginPath } from 'shared/routes';
import { BrandLockup, PageShell } from 'shared/ui';

// The fulfilment URL AWS Marketplace is given. A buyer never reads this: they
// arrive by POST, which the same path answers with the token exchange. This is
// what a GET gets — AWS fetches the URL and requires a 200 before it will
// accept it, and anyone who keeps the link reaches it too.
interface Props {
  subscriptionsUrl: string;
  /** My Account in AWS Marketplace Express Checkout. Null where the listing is not sold that way. */
  expressAccountUrl: string | null;
  [key: string]: unknown;
}

export default function MarketplaceLandingPage() {
  const { subscriptionsUrl, expressAccountUrl } = usePage<Props>().props;

  return (
    <PageShell variant="centered">
      <Head title="AWS Marketplace" />
      <Paper p="xl" radius="md" w="100%" maw={420}>
        <Stack gap="md">
          <BrandLockup />
          <Title order={3}>Finish setting up from AWS Marketplace</Title>
          <Text size="sm" c="dimmed">
            AWS Marketplace brings you here after you subscribe to Aixle Flow. You&apos;ve opened this page directly, so
            there&apos;s nothing to set up yet.
          </Text>
          <Text size="sm" c="dimmed">
            Open your subscription in AWS Marketplace and choose <b>Set up your account</b>.
          </Text>
          <Button fullWidth size="lg" component="a" href={subscriptionsUrl}>
            Go to AWS Marketplace
          </Button>
          {expressAccountUrl && (
            <>
              <Text size="sm" c="dimmed">
                Bought with Express Checkout, with an email or social login and a card? Open your subscription in My
                Account and choose <b>Set up product</b>.
              </Text>
              <Button fullWidth size="lg" variant="default" component="a" href={expressAccountUrl}>
                Go to My Account
              </Button>
            </>
          )}
          <Text size="sm" c="dimmed">
            Already set up? <Anchor href={loginPath()}>Sign in</Anchor>
          </Text>
        </Stack>
      </Paper>
    </PageShell>
  );
}
