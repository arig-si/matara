<script lang="ts">
  import {
    Alert,
    AvatarMenuTrigger,
    AttentionText,
    Badge,
    BlockStack,
    Breadcrumb,
    Button,
    ButtonLink,
    Card,
    CardSection,
    CodeBlock,
    DetailLine,
    EmptyState,
    Fact,
    Facts,
    Field,
    FieldLabel,
    FormDialog,
    IconMark,
    InlineStack,
    Input,
    Link,
    LinkMenu,
    Menu,
    MenuContent,
    MenuGroup,
    MenuGroupLabel,
    MenuItem,
    MenuTrigger,
    NodeTree,
    Page,
    PageHeader,
    Progress,
    SecondaryText,
    SectionHeading,
    StarMark,
    StepLine,
    Surface,
    Table,
    TableCell,
    TableRow,
    TableSection,
    Timestamp,
    TopBar,
    buttonVariants,
    toast,
    type TreeLevel,
  } from '../design-system'
  import { LockIcon } from '@lucide/svelte'
  import Panel from './Panel.svelte'

  const link = { href: '#' }
  let dialogOpen = $state(false)
  let dialogError = $state<string | null>(null)

  let older = $state(false)
  const ponds = $derived(
    (older ? [3, 2, 1] : [3, 2]).map((n) => ({ id: String(n), number: n, link, current: n === 3 })),
  )

  const flock: TreeLevel = {
    root: { id: 'pond-lead', label: 'Head duck', link },
    branchesLabel: 'Head duck sends to',
    branches: [
      { id: 'drainer', node: { id: 'pond-drainer', label: 'Drainer', link } },
      {
        id: 'gardeners',
        group: {
          id: 'pond-gardeners',
          label: 'Gardeners',
          root: { id: 'pond-planter', label: 'Planter', link },
          branchesLabel: 'Planter sends to',
          branches: [{ id: 'weeder', node: { id: 'pond-weeder', label: 'Weeder' } }],
          loose: [],
        },
      },
    ],
    loose: [{ id: 'visitor', node: { id: 'pond-visitor', label: 'Visiting goose' } }],
  }
</script>

<div class="grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-2">
  <Panel label="Breadcrumb and step line">
    <div class="flex flex-col gap-4">
      <Breadcrumb items={[{ label: 'Floors', link }, { label: 'Pond maintenance' }]} />
      <StepLine label="Progress of the order" current="Delivered" next="Accepted" number={4} total={5} />
      <StepLine label="Finished order" current="Cancelled" />
    </div>
  </Panel>

  <Panel label="Facts and progress">
    <Facts>
      <Fact label="Spent" value="$4.20 of $10.00" class="min-w-44"><Progress label="Budget spent" value={42} /></Fact>
      <Fact label="Budget" value="$5.00 of $5.00" note="Over budget" flagged class="min-w-44"><Progress label="Budget used up" value={100} tone="warning" /></Fact>
    </Facts>
  </Panel>

  <Panel label="Form dialog">
    <Button variant="outline" onclick={() => { dialogOpen = true; dialogError = null }}>Rename pond</Button>
    <FormDialog
      open={dialogOpen}
      title="Rename the pond"
      error={dialogError}
      submitLabel="Save"
      onSubmit={() => { dialogError = 'That name is taken.' }}
      onClose={() => (dialogOpen = false)}
    >
      {#snippet description()}Everyone on the pond sees the new name.{/snippet}
      <Field><FieldLabel>Name</FieldLabel><Input defaultValue="North pond" /></Field>
    </FormDialog>
  </Panel>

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
    <Table label="Ducks by pond" columns={[{ label: 'Duck' }, { label: 'Role' }, { label: 'Loaves', align: 'right' }]}>
      <TableSection>
        {#snippet heading()}North pond{/snippet}
        <TableRow><TableCell>Puddles</TableCell><TableCell>Drainer</TableCell><TableCell>4</TableCell></TableRow>
        <TableRow><TableCell>Waddles</TableCell><TableCell>Gardener</TableCell><TableCell>12</TableCell></TableRow>
      </TableSection>
      <TableSection>
        {#snippet heading()}South pond{/snippet}
        <TableRow><TableCell>Bill</TableCell><TableCell>Painter</TableCell><TableCell>1</TableCell></TableRow>
      </TableSection>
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

  <Panel label="Link" class="lg:col-span-2">
    <p>Read the <Link href="#top">pond rules</Link> before you swim.</p>
  </Panel>

  <Panel label="Secondary and attention text">
    <p>Pond maintenance <SecondaryText>· 2 open Asks</SecondaryText> <AttentionText>· 1 needs you</AttentionText></p>
  </Panel>

  <Panel label="Icon marks and link menu">
    <InlineStack>
      <IconMark icon={LockIcon} label="Locked" />
      <StarMark label="Favorite" />
      <LinkMenu
        label="Switch pond"
        items={ponds}
        more={older ? undefined : { label: 'Show older ponds', onSelect: () => (older = true) }}
      >
        {#snippet item(pond)}Pond {pond.number}{/snippet}
      </LinkMenu>
    </InlineStack>
  </Panel>

  <Panel label="Node tree" class="lg:col-span-2">
    <NodeTree tree={flock} />
  </Panel>

  <Panel label="Section heading">
    <SectionHeading title="The north pond">
      {#snippet marks()}<StarMark label="Favorite" />{/snippet}
      {#snippet actions()}<Button variant="outline" size="sm">Rename pond</Button>{/snippet}
    </SectionHeading>
  </Panel>

  <Panel label="Code block">
    <CodeBlock text="Help me build my first pond." />
  </Panel>

  <Panel label="Secondary destructive button">
    <Button variant="destructive-secondary">Drain the pond…</Button>
  </Panel>

  <Panel label="Table: secondary content">
    <Table label="Ducks that need you" columns={[{ label: 'Duck' }, { label: 'Pond' }]}>
      <TableSection tone="attention">
        {#snippet heading()}Needs you{/snippet}
        <TableRow><TableCell><Link href="#top">Puddles</Link></TableCell><TableCell tone="secondary">North</TableCell></TableRow>
      </TableSection>
      <TableSection tone="secondary">
        {#snippet heading()}Gone home{/snippet}
        <TableRow tone="secondary"><TableCell><Link href="#top">Bill</Link></TableCell><TableCell>South</TableCell></TableRow>
      </TableSection>
    </Table>
  </Panel>

  <Panel label="Block stack and inline stack" class="lg:col-span-2">
    <BlockStack gap="large">
      {#each ['tight', 'small', 'medium', 'large', 'loose'] as const as gap (gap)}
        <InlineStack {gap}><Badge>{gap}</Badge><Badge variant="outline">{gap}</Badge><Badge variant="ink">{gap}</Badge></InlineStack>
      {/each}
      <InlineStack justify="between"><Badge>Start</Badge><Badge>End</Badge></InlineStack>
      <BlockStack gap="tight" align="start"><Badge>Stacked</Badge><Badge>Vertically</Badge></BlockStack>
    </BlockStack>
  </Panel>

  <Panel label="Surface">
    <BlockStack>
      {#each ['card', 'code', 'table', 'placeholder', 'popup'] as const as surface (surface)}
        <Surface {surface}><InlineStack justify="between"><Badge variant="outline">{surface}</Badge></InlineStack></Surface>
      {/each}
    </BlockStack>
  </Panel>

  <Panel label="Card with header and section">
    <Card title="Revision 3">
      {#snippet marks()}<Badge variant="success">Default</Badge>{/snippet}
      {#snippet actions()}<Button variant="outline" size="sm">Switch</Button>{/snippet}
      <CardSection title="Skills"><p>Drain, refill, repaint.</p></CardSection>
    </Card>
  </Panel>

  <Panel label="Button link">
    <InlineStack gap="medium">
      <ButtonLink href="#top" variant="outline" size="sm">Go to the pond</ButtonLink>
    </InlineStack>
  </Panel>

  <Panel label="Detail line">
    <p>In handoff</p>
    <DetailLine>Needs you · 1 open Ask</DetailLine>
  </Panel>

  <Panel label="Account menu">
    <InlineStack>
      <Menu>
        <AvatarMenuTrigger label="Sample account" name="puddles@pond.example" />
        <MenuContent>
          <MenuGroup>
            <MenuGroupLabel variant="email">puddles@pond.example</MenuGroupLabel>
            <MenuItem value="settings">Settings</MenuItem>
          </MenuGroup>
        </MenuContent>
      </Menu>
    </InlineStack>
  </Panel>

  <Panel label="Menu: current and link items">
    <InlineStack>
      <Menu>
        <MenuTrigger variant="outline" size="sm">Revisions</MenuTrigger>
        <MenuContent>
          <MenuItem value="3" current>Revision 3</MenuItem>
          <MenuItem value="2">Revision 2</MenuItem>
          <MenuItem value="more" looksLikeLink>Show older Revisions</MenuItem>
        </MenuContent>
      </Menu>
    </InlineStack>
  </Panel>
</div>
