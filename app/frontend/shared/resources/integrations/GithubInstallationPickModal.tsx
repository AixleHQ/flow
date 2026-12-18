import { router } from '@inertiajs/react';
import { Button, Group, Modal, Radio, Stack, Text } from '@mantine/core';
import { useState } from 'react';

import type { GithubInstallationChoice } from './GithubConnectModal';

interface Props {
  choices: GithubInstallationChoice[];
  basePath: string;
}

const describeChoice = (choice: GithubInstallationChoice) =>
  [
    choice.accountType === 'User' ? 'Personal account' : 'Organization',
    choice.repositorySelection === 'all' ? 'all repositories' : 'selected repositories',
  ].join(' · ');

export const GithubInstallationPickModal = ({ choices, basePath }: Props) => {
  const [dismissed, setDismissed] = useState(false);
  const [picked, setPicked] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const connect = () => {
    if (!picked) return;

    setSaving(true);
    router.post(
      `${basePath}/github_app_link_pick`,
      { installationId: Number(picked) },
      { preserveScroll: true, onFinish: () => setSaving(false) },
    );
  };

  return (
    <Modal
      opened={choices.length > 0 && !dismissed}
      onClose={() => setDismissed(true)}
      title="Choose the GitHub installation"
      centered
    >
      <Stack gap="md">
        <Text size="sm" c="dimmed">
          GitHub lists these installations of the app for you. Pick the one this project should use.
        </Text>
        <Radio.Group value={picked} onChange={setPicked}>
          <Stack gap="sm">
            {choices.map((choice) => (
              <Radio
                key={choice.id}
                value={String(choice.id)}
                label={choice.accountLogin}
                description={describeChoice(choice)}
              />
            ))}
          </Stack>
        </Radio.Group>
        <Group justify="flex-end">
          <Button variant="default" onClick={() => setDismissed(true)}>
            Cancel
          </Button>
          <Button onClick={connect} loading={saving} disabled={!picked}>
            Connect
          </Button>
        </Group>
      </Stack>
    </Modal>
  );
};
