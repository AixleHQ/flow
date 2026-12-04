import { Head, usePage } from '@inertiajs/react';

import type { Integration, Project } from '@/types/generated';

import type { AzureDevopsProps } from 'shared/resources/integrations/AzureDevopsConnectModal';
import type { GithubProps } from 'shared/resources/integrations/GithubConnectModal';
import {
  type AwsOidcProps,
  type BitbucketProps,
  type GoogleProps,
  type InsightsProps,
  IntegrationsContent,
  type SlackProps,
  type TeamsProps,
} from 'shared/resources/integrations/IntegrationsContent';
import type { JiraProps } from 'shared/resources/integrations/JiraConnectModal';
import type { LinearProps } from 'shared/resources/integrations/LinearConnectModal';
import type { YoutrackProps } from 'shared/resources/integrations/YoutrackConnectModal';
import { companyProjectIntegrationsPath } from 'shared/routes';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

interface Props {
  project: Project;
  integrations: Integration[];
  azureDevops?: AzureDevopsProps;
  github?: GithubProps;
  bitbucket?: BitbucketProps;
  jira?: JiraProps;
  gitlab?: { oauthEnabled: boolean };
  linear?: LinearProps;
  youtrack?: YoutrackProps;
  slack?: SlackProps;
  teams?: TeamsProps;
  insights?: InsightsProps;
  awsOidc?: AwsOidcProps;
  google?: GoogleProps;
}

const IntegrationsPage = () => {
  const {
    project,
    integrations,
    azureDevops,
    github,
    bitbucket,
    jira,
    gitlab,
    linear,
    youtrack,
    slack,
    teams,
    insights,
    awsOidc,
    google,
  } = usePage<{
    props: Props;
  }>().props as unknown as Props;

  return (
    <>
      <Head title={`Integrations — ${project.name}`} />
      <IntegrationsContent
        integrations={integrations}
        basePath={companyProjectIntegrationsPath(project.id)}
        title="Integrations"
        projectId={project.id}
        azureDevops={azureDevops}
        github={github}
        bitbucket={bitbucket}
        jira={jira}
        gitlab={gitlab}
        linear={linear}
        youtrack={youtrack}
        slack={slack}
        teams={teams}
        insights={insights}
        awsOidc={awsOidc}
        google={google}
      />
    </>
  );
};

setPageLayout(IntegrationsPage, persistentProjectLayout);

export default IntegrationsPage;
