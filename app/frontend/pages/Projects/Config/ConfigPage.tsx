import { Head, usePage } from '@inertiajs/react';

import type { ConfigItem, Project } from '@/types/generated';

import { ConfigItemsContent } from 'shared/resources/config-items/ConfigItemsContent';
import { companyProjectConfigItemsPath } from 'shared/routes';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

type Props = {
  project: Project;
  configItems: ConfigItem[];
};

const ConfigPage = () => {
  const { project, configItems } = usePage<Props>().props;

  return (
    <>
      <Head title={`Secrets & Variables — ${project.name}`} />
      <ConfigItemsContent
        configItems={configItems}
        basePath={companyProjectConfigItemsPath(project.id)}
        title="Secrets & Variables"
      />
    </>
  );
};

setPageLayout(ConfigPage, persistentProjectLayout);

export default ConfigPage;
