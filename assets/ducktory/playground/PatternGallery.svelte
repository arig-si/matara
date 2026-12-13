<script lang="ts">
  import {
    Alert,
    Badge,
    Breadcrumb,
    Button,
    CenteredPage,
    ConfirmDialog,
    Disclosure,
    Drawer,
    EmptyState,
    Expandable,
    Fact,
    Facts,
    Field,
    FieldLabel,
    PageHeader,
    Page,
    PasswordInput,
    Progress,
    Prose,
    StepLine,
    Table,
    TableBody,
    TableCell,
    TableHead,
    TableHeaderCell,
    TableRow,
    TableSectionRow,
    Timestamp,
    TopBar,
    toast,
    buttonVariants,
  } from '../design-system'
  import Panel from './Panel.svelte'

  let drawerOpen = $state(false)
  let lastAnswer = $state('nothing yet')

  const prose =
    '<h3>What should the ducks know?</h3><p>Read the <a href="#">pond rules</a>.</p><ul><li>No bread after <code>18:00</code></li><li>Bring a towel</li></ul>'
  const link = { href: '#' }
</script>

<div class="grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-2">
  <Panel label="Badge: warning">
    <div class="flex flex-wrap gap-2"><Badge variant="warning">On hold</Badge><Badge variant="warning">Paused</Badge></div>
  </Panel>

  <Panel label="Progress">
    <div class="flex flex-col gap-3">
      <Progress value={35} label="Budget used" />
      <Progress value={82} label="Budget nearly used" tone="warning" />
      <Progress value={100} label="Budget used up" tone="destructive" />
      <Progress value={100} label="Done" tone="success" />
    </div>
  </Panel>

  <Panel label="Password input">
    <div class="flex flex-col gap-4">
      <Field><FieldLabel>Password</FieldLabel><PasswordInput value="quackquackquack" /></Field>
      <Field invalid><FieldLabel>Invalid</FieldLabel><PasswordInput value="short" invalid /></Field>
    </div>
  </Panel>

  <Panel label="Alert">
    <div class="flex flex-col gap-3">
      <Alert title="Development mailbox">Sign-in emails land there.</Alert>
      <Alert tone="success">Delivery accepted.</Alert>
      <Alert tone="warning" title="Out of budget">The work is paused.</Alert>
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

  <Panel label="Disclosure and expandable">
    <div class="flex flex-col gap-4">
      <Disclosure summary="Earlier answers"><p class="text-sm">Ducks prefer the north bank.</p></Disclosure>
      <Expandable collapsedHeight={60} moreLabel="Read all">
        {#each Array.from({ length: 6 }, (_, i) => i) as line (line)}
          <p>Line {line + 1} of a long request about reeds, lilies and the north bank.</p>
        {/each}
      </Expandable>
    </div>
  </Panel>

  <Panel label="Drawer and confirm dialog">
    <div class="flex flex-wrap items-center gap-3">
      <Button variant="outline" onclick={() => (drawerOpen = true)}>Open drawer</Button>
      <ConfirmDialog
        triggerLabel="Drain pond"
        triggerVariant="destructive"
        title="Drain the pond?"
        description="This can't be undone."
        confirmLabel="Drain it"
        onConfirm={() => (lastAnswer = 'drained')}
      />
      <span class="text-sm text-muted-foreground">Last answer: {lastAnswer}</span>
    </div>
    <Drawer open={drawerOpen} title="Plant reeds" description="Station: Gardeners" onClose={() => (drawerOpen = false)}>
      <Prose html={prose} />
      <Button class="self-start">Do something</Button>
    </Drawer>
  </Panel>

  <Panel label="Prose">
    <Prose html={prose} />
  </Panel>

  <Panel label="Breadcrumb and step line">
    <div class="flex flex-col gap-4">
      <Breadcrumb items={[{ label: 'Floors', link }, { label: 'Pond maintenance' }]} />
      <StepLine label="Progress of the order" current="In review" next="Done" number={3} total={4} />
      <StepLine label="Finished order" current="Done" />
    </div>
  </Panel>

  <Panel label="Facts and timestamp">
    <Facts>
      <Fact label="Spent" value="$4.20" note="of $10.00" />
      <Fact label="Budget" value="$10.00" note="nearly used up" flagged />
      <Fact label="Started" value="Today">
        <Timestamp datetime="2026-12-16T08:00:00Z" label="3 h ago" exact="2026-12-16 08:00:00 UTC" />
      </Fact>
    </Facts>
  </Panel>

  <Panel label="Empty state">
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
            {#snippet above()}<Breadcrumb items={[{ label: 'Floors', link }, { label: 'Pond maintenance' }]} />{/snippet}
            {#snippet actions()}<Button size="sm">Edit</Button>{/snippet}
          </PageHeader>
        {/snippet}
      </Page>
    </div>
  </Panel>

  <Panel label="Centered page" class="lg:col-span-2">
    <CenteredPage title="Log in" description="Use your work email."><Button>Continue</Button></CenteredPage>
  </Panel>
</div>
