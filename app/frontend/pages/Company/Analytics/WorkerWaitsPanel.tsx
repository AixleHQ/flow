import { Box, Grid, Paper, SimpleGrid, Table, Text } from '@mantine/core';
import { useMemo } from 'react';
import { Bar, BarChart, CartesianGrid, ResponsiveContainer, Tooltip as RechartsTooltip, XAxis, YAxis } from 'recharts';

import { CHART_ACCENT, chartTooltipStyle, type PeriodWindow } from 'shared/analytics/chartHelpers';
import { AddWorkersPrompt } from 'shared/ui/AddWorkersPrompt';

import {
  type Bucket,
  formatWait,
  hourSpan,
  type WaitBar,
  waitsByHourOfDay,
  waitsOverTime,
  type WorkerWaits,
} from './workerWaits';

const HOUR = 3600;

const OVER_TIME: Record<Bucket, string> = {
  day: 'Time waiting per day',
  week: 'Time waiting per week',
  month: 'Time waiting per month',
};

function sessionCount(count: number) {
  return `${count.toLocaleString('en-US')} ${count === 1 ? 'session' : 'sessions'}`;
}

function WaitChart({
  title,
  note,
  bars,
  tooltipLabel,
}: {
  title: string;
  note: string;
  bars: WaitBar[];
  tooltipLabel: (bar: WaitBar) => string;
}) {
  const inHours = Math.max(...bars.map((bar) => bar.seconds)) >= 2 * HOUR;
  const unit = inHours ? HOUR : 60;
  const data = bars.map((bar) => ({ ...bar, waited: bar.seconds / unit }));

  return (
    <Paper withBorder px={20} py={18} radius="md" bg="var(--app-bg-card)" h="100%">
      <Text size="sm" fw={600}>
        {title}
      </Text>
      <Text size="xs" c="dimmed" mt={2} mb="md">
        {note}
      </Text>
      <ResponsiveContainer width="100%" height={200}>
        <BarChart data={data} margin={{ top: 4, right: 8, bottom: 0, left: -10 }} barCategoryGap={2}>
          <CartesianGrid strokeDasharray="3 3" stroke="var(--app-border-subtle)" vertical={false} />
          <XAxis dataKey="label" tick={{ fontSize: 11 }} interval="preserveStartEnd" minTickGap={24} />
          <YAxis
            tick={{ fontSize: 11 }}
            allowDecimals={false}
            tickFormatter={(value: number) => (inHours ? `${value}h` : `${value}m`)}
          />
          <RechartsTooltip
            contentStyle={chartTooltipStyle}
            cursor={{ fill: 'var(--app-bg-elevated)', stroke: 'none' }}
            labelFormatter={(_, payload) => (payload?.[0] ? tooltipLabel(payload[0].payload as WaitBar) : '')}
            formatter={(_, __, item) => {
              const bar = item.payload as WaitBar;
              return [`${formatWait(bar.seconds)} · ${sessionCount(bar.sessions)}`, 'Waited'];
            }}
          />
          <Bar dataKey="waited" fill={CHART_ACCENT} radius={[4, 4, 0, 0]} maxBarSize={28} />
        </BarChart>
      </ResponsiveContainer>
    </Paper>
  );
}

/**
 * What waited because every worker of the company was busy. Waits alone: never a
 * share of all sessions, busy or idle workers (docs/design/worker-priorities.md §7.6).
 * Absent when nothing waited long enough to matter.
 */
export function WorkerWaitsPanel({
  waits,
  from,
  to,
}: { waits?: WorkerWaits | null } & Pick<PeriodWindow, 'from' | 'to'>) {
  const overTime = useMemo(
    () => (waits ? waitsOverTime(waits.hours, waits.bucket, { from, to }) : []),
    [waits, from, to],
  );
  const byHour = useMemo(() => (waits ? waitsByHourOfDay(waits.hours) : []), [waits]);

  if (!waits) return null;

  const worstHour = byHour.reduce((worst, bar) => (bar.seconds > worst.seconds ? bar : worst));
  const stats = [
    { label: 'Sessions that waited', value: waits.sessions.toLocaleString('en-US') },
    { label: 'Total time waiting', value: formatWait(waits.seconds) },
    { label: 'Typical wait', value: formatWait(waits.medianSeconds) },
    { label: '1 in 20 waited over', value: formatWait(waits.p95Seconds) },
  ];

  return (
    <Box component="section" aria-labelledby="worker-waits-heading" mt="xl" mb="xl">
      <Text component="h2" size="md" fw={600} id="worker-waits-heading">
        Waiting for workers
      </Text>
      <Text size="sm" c="dimmed" mt={2} mb="md">
        Sessions that had to wait because all your workers were busy.
      </Text>

      <Paper withBorder radius="md" mb="md" bg="var(--app-bg-card)" style={{ overflow: 'hidden' }}>
        <SimpleGrid cols={{ base: 2, sm: 4 }} spacing={0}>
          {stats.map((stat, index) => (
            <Box
              key={stat.label}
              px={20}
              py={16}
              style={{ borderLeft: index === 0 ? undefined : '1px solid var(--app-border-default)' }}
            >
              <Text c="dimmed" tt="uppercase" fw={600} mb={8} style={{ fontSize: 10, letterSpacing: '0.06em' }}>
                {stat.label}
              </Text>
              <Text
                fw={500}
                lh={1}
                style={{ fontSize: 22, letterSpacing: '-0.02em', fontFamily: 'var(--app-font-mono)' }}
              >
                {stat.value}
              </Text>
            </Box>
          ))}
        </SimpleGrid>
      </Paper>

      <Grid mb="md" gap="md">
        <Grid.Col span={{ base: 12, md: 6 }}>
          <WaitChart
            title={OVER_TIME[waits.bucket]}
            note="All sessions added up, by when each joined the queue"
            bars={overTime}
            tooltipLabel={(bar) => (waits.bucket === 'week' ? `Week of ${bar.label}` : bar.label)}
          />
        </Grid.Col>
        <Grid.Col span={{ base: 12, md: 6 }}>
          <WaitChart
            title="Time waiting by hour of the day"
            note={`Peaks for sessions that join at ${hourSpan(Number(worstHour.key))}, your time`}
            bars={byHour}
            tooltipLabel={(bar) => hourSpan(Number(bar.key))}
          />
        </Grid.Col>
      </Grid>

      <Paper withBorder px={20} py={10} radius="md" bg="var(--app-bg-card)" mb="md">
        <Table verticalSpacing={10} horizontalSpacing={0}>
          <Table.Thead>
            <Table.Tr>
              {['Project', 'Sessions that waited', 'Total time waiting', '1 in 20 waited over'].map(
                (heading, index) => (
                  <Table.Th key={heading} ta={index === 0 ? undefined : 'right'}>
                    <Text span size="xs" c="dimmed" tt="uppercase" style={{ letterSpacing: 0.4 }}>
                      {heading}
                    </Text>
                  </Table.Th>
                ),
              )}
            </Table.Tr>
          </Table.Thead>
          <Table.Tbody>
            {waits.projects.map((project) => (
              <Table.Tr key={project.projectId}>
                <Table.Th scope="row" fw={500}>
                  {project.projectName}
                </Table.Th>
                <Table.Td ta="right">{project.sessions.toLocaleString('en-US')}</Table.Td>
                <Table.Td ta="right">{formatWait(project.seconds)}</Table.Td>
                <Table.Td ta="right">{formatWait(project.p95Seconds)}</Table.Td>
              </Table.Tr>
            ))}
          </Table.Tbody>
        </Table>
      </Paper>

      <AddWorkersPrompt prompt={waits.addWorkers} lookingBack />
    </Box>
  );
}
