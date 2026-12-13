<script lang="ts">
  import {
    Alert,
    Badge,
    Button,
    EmptyState,
    Page,
    PageHeader,
    Table,
    TableBody,
    TableCell,
    TableHead,
    TableHeaderCell,
    TableRow,
    TableSectionRow,
    Timestamp,
    TopBar,
    buttonVariants,
    toast,
  } from '../design-system'
  import Panel from './Panel.svelte'

  const link = { href: '#' }
</script>

<div class="grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-2">
  <Panel label="Badge: warning">
    <div class="flex flex-wrap gap-2"><Badge variant="warning">On hold</Badge><Badge variant="warning">Paused</Badge></div>
  </Panel>

  <Panel label="Alert">
    <div class="flex flex-col gap-3">
      <Alert title="Development mailbox">Sign-in emails land there.</Alert>
      <Alert tone="success">Delivery accepted.</Alert>
      <Alert tone="warning" title="Connection lost">Reconnecting…</Alert>
      <Alert tone="destructive">That could not be sent.</Alert>
    </div>
  </Panel>

  <Panel label="Toast">
    <div class="flex flex-wrap gap-3">
      <Button variant="outline" onclick={() => toast('Link copied')}>Plain</Button>
      <Button variant="outline" onclick={() => toast.success('Changes saved')}>Success</Button>
      <Button variant="outline" onclick={() => toast.error('Could not save', { duration: Infinity })}>Error</Button>
    </div>
  </Panel>

  <Panel label="Timestamp">
    <Timestamp datetime="2026-12-16T08:00:00Z" label="3 h ago" exact="2026-12-16 08:00:00 UTC" />
  </Panel>

  <Panel label="Empty state" class="lg:col-span-2">
    <EmptyState title="No Work Orders yet">Place one from the command line and it shows up here.</EmptyState>
  </Panel>

  <Panel label="Table" class="lg:col-span-2">
    <Table label="Ducks by pond">
      <TableHead>
        <TableRow>
          <TableHeaderCell>Duck</TableHeaderCell>
          <TableHeaderCell>Role</TableHeaderCell>
          <TableHeaderCell align="right">Loaves</TableHeaderCell>
        </TableRow>
      </TableHead>
      <TableBody>
        <TableSectionRow columns={3}>North pond</TableSectionRow>
        <TableRow><TableCell>Puddles</TableCell><TableCell>Drainer</TableCell><TableCell align="right">4</TableCell></TableRow>
        <TableRow><TableCell>Waddles</TableCell><TableCell>Gardener</TableCell><TableCell align="right">12</TableCell></TableRow>
        <TableSectionRow columns={3}>South pond</TableSectionRow>
        <TableRow><TableCell>Bill</TableCell><TableCell>Painter</TableCell><TableCell align="right">1</TableCell></TableRow>
      </TableBody>
    </Table>
  </Panel>

  <Panel label="Top bar and page header" class="lg:col-span-2">
    <div class="flex flex-col gap-4">
      <TopBar home={link} links={[{ label: 'Work Orders', link, current: true, count: 3, countLabel: 'Needs you: 3' }, { label: 'Floors', link }]}>
        {#snippet end()}<a href="#top" class={buttonVariants({ variant: 'outline', size: 'sm' })}>Log in</a>{/snippet}
      </TopBar>
      <Page>
        {#snippet header()}
          <PageHeader title="Pond maintenance" description="Keeps the water clean.">
            {#snippet actions()}<Button size="sm">Edit</Button>{/snippet}
          </PageHeader>
        {/snippet}
      </Page>
    </div>
  </Panel>
</div>
