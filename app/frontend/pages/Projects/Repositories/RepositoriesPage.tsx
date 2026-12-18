import { Head, usePage } from '@inertiajs/react';

import type { Project, Repository } from '@/types/generated';

import { RepositoriesContent } from 'shared/resources/repositories/RepositoriesContent';
import { companyProjectRepositoriesPath } from 'shared/routes';

import { persistentProjectLayout, setPageLayout } from '../ProjectLayout';

type Props = {
  project: Project;
  repositories: Repository[];
  editBranches?: string[];
};

const RepositoriesPage = () => {
  const { project, repositories, editBranches } = usePage<Props>().props;

  return (
    <>
      <Head title={`Repositories — ${project.name}`} />
      <RepositoriesContent
        repositories={repositories}
        editBranches={editBranches}
        basePath={companyProjectRepositoriesPath(project.id)}
        title="Repositories"
      />
    </>
  );
};

setPageLayout(RepositoriesPage, persistentProjectLayout);

export default RepositoriesPage;
