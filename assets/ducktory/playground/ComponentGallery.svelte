<script lang="ts">
  import {
    Badge,
    Button,
    Card,
    CardContent,
    CardDescription,
    CardFooter,
    CardHeader,
    CardTitle,
    Checkbox,
    Dialog,
    DialogClose,
    DialogContent,
    DialogDescription,
    DialogFooter,
    DialogHeader,
    DialogTitle,
    DialogTrigger,
    Drawer,
    DrawerContent,
    DrawerDescription,
    DrawerTitle,
    DuckIcon,
    Expandable,
    Collapsible,
    CollapsiblePanel,
    CollapsibleTrigger,
    Prose,
    Field,
    FieldDescription,
    FieldError,
    FieldLabel,
    Input,
    Link,
    Menu,
    MenuContent,
    MenuGroup,
    MenuGroupLabel,
    MenuItem,
    MenuSeparator,
    MenuTrigger,
    PasswordInput,
    Radio,
    RadioGroup,
    Select,
    Separator,
    Switch,
    Tabs,
    TabsList,
    TabsPanel,
    TabsTab,
    Textarea,
    Tooltip,
    buttonVariants,
    Gantt,
    type GanttTask,
  } from '../design-system'
  import {
    ArrowRightIcon,
    ChevronDownIcon,
    CopyIcon,
    PencilIcon,
    PlusIcon,
    SettingsIcon,
    Trash2Icon,
  } from '@lucide/svelte'
  import Panel from './Panel.svelte'
  import { pondLanes, pondTasks } from './fixtures'
  import { endedLanes, endedTasks, runningLanes, runningNow, runningTasks } from './run-fixtures'
  import { workGaps, workLanes, workNow, workTasks } from './work-fixtures'

  const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms))

  let pondName = $state('Ducktory HQ')
  let notifications = $state(true)
  let selectedTask = $state<GanttTask | null>(null)
  let plan = $state<string | null>('pond')
  let drawerOpen = $state(false)
  let drawerSide = $state<'right' | 'bottom'>('right')
  let drawerModal = $state(true)
  let clicksBehind = $state(0)

  function openDrawer(side: 'right' | 'bottom', modal = true) {
    drawerSide = side
    drawerModal = modal
    drawerOpen = true
  }
</script>

<div class="grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-2">
  <Panel label="Button" class="lg:col-span-2">
    <div class="flex flex-col gap-5">
      <div class="flex flex-wrap items-center gap-3">
        <Button>Primary</Button>
        <Button variant="brand">Brand</Button>
        <Button variant="secondary">Secondary</Button>
        <Button variant="outline">Outline</Button>
        <Button variant="ghost">Ghost</Button>
        <Button variant="destructive">Destructive</Button>
        <Button variant="link">Link</Button>
      </div>
      <div class="flex flex-wrap items-center gap-3">
        <Button size="sm">Small</Button>
        <Button>Medium</Button>
        <Button size="lg" variant="brand">Large <ArrowRightIcon /></Button>
        <Button variant="outline" size="icon" aria-label="Add"><PlusIcon /></Button>
        <Button disabled>Disabled</Button>
        <Button onclick={() => wait(1500)} pendingAnnouncement="Saving" class="min-w-24">
          <span class="in-data-pending:hidden">Save</span>
          <span class="hidden in-data-pending:inline">Saving…</span>
        </Button>
      </div>
    </div>
  </Panel>

  <Panel label="Badge">
    <div class="flex flex-wrap gap-2">
      <Badge>Neutral</Badge>
      <Badge variant="ink">Ink</Badge>
      <Badge variant="brand">Brand</Badge>
      <Badge variant="success">Success</Badge>
      <Badge variant="destructive">Destructive</Badge>
      <Badge variant="outline">Outline</Badge>
    </div>
  </Panel>

  <Panel label="Tooltip and menu">
    <div class="flex flex-wrap items-center gap-3">
      <Tooltip content="Copy the pond link">
        {#snippet children({ props })}
          <button {...props} class={buttonVariants({ variant: 'outline', size: 'icon' })} aria-label="Copy link">
            <CopyIcon />
          </button>
        {/snippet}
      </Tooltip>
      <Menu>
        <MenuTrigger class={buttonVariants({ variant: 'outline' })}>Actions <ChevronDownIcon /></MenuTrigger>
        <MenuContent>
          <MenuGroup>
            <MenuGroupLabel>Pond</MenuGroupLabel>
            <MenuItem value="rename"><PencilIcon /> Rename</MenuItem>
            <MenuItem value="settings"><SettingsIcon /> Settings</MenuItem>
          </MenuGroup>
          <MenuSeparator />
          <MenuItem value="delete" class="text-destructive"><Trash2Icon /> Delete</MenuItem>
        </MenuContent>
      </Menu>
    </div>
  </Panel>

  <Panel label="Form controls">
    <div class="flex flex-col gap-5">
      <Field>
        <FieldLabel>Pond name</FieldLabel>
        <Input bind:value={pondName} placeholder="Name your pond" />
        <FieldDescription>Shown to everyone in your flock.</FieldDescription>
      </Field>
      <Field>
        <FieldLabel>New password</FieldLabel>
        <PasswordInput autocomplete="new-password" />
      </Field>
      <Field invalid>
        <FieldLabel>Email</FieldLabel>
        <Input type="email" value="quack@" aria-invalid="true" />
        <FieldError match>Enter a full email address.</FieldError>
      </Field>
      <Field>
        <FieldLabel>Plan</FieldLabel>
        <Select
          bind:value={plan}
          placeholder="Choose a plan"
          items={[
            { value: 'puddle', label: 'Puddle (free)' },
            { value: 'pond', label: 'Pond' },
            { value: 'lake', label: 'Lake' },
            { value: 'ocean', label: 'Ocean', disabled: true },
          ]}
        />
      </Field>
      <Field>
        <FieldLabel>Notes</FieldLabel>
        <Textarea placeholder="Anything the ducks should know?" />
      </Field>
    </div>
  </Panel>

  <Panel label="Choices">
    <div class="flex flex-col gap-5">
      <div class="flex flex-col gap-3">
        <Checkbox defaultChecked>Send me the weekly quack</Checkbox>
        <Checkbox defaultChecked="indeterminate">Some ponds selected</Checkbox>
        <Checkbox disabled>Disabled option</Checkbox>
      </div>
      <Separator />
      <Field>
        <FieldLabel>Delivery speed</FieldLabel>
        <RadioGroup defaultValue="waddle">
          <Radio value="waddle">Waddle (3–5 days)</Radio>
          <Radio value="swim">Swim (2 days)</Radio>
          <Radio value="fly">Fly (overnight)</Radio>
        </RadioGroup>
      </Field>
      <Separator />
      <div class="flex flex-col gap-3">
        <Switch bind:checked={notifications}>Notifications</Switch>
        <Switch disabled>Night mode (soon)</Switch>
      </div>
    </div>
  </Panel>

  <Panel label="Tabs">
    <Tabs defaultValue="overview">
      <TabsList aria-label="Pond sections">
        <TabsTab value="overview">Overview</TabsTab>
        <TabsTab value="ducks">Ducks</TabsTab>
        <TabsTab value="billing">Billing</TabsTab>
      </TabsList>
      <TabsPanel value="overview" class="text-muted-foreground">Everything is calm on the pond today.</TabsPanel>
      <TabsPanel value="ducks" class="text-muted-foreground">Twelve ducks, all accounted for.</TabsPanel>
      <TabsPanel value="billing" class="text-muted-foreground">Next invoice: one loaf of bread.</TabsPanel>
    </Tabs>
  </Panel>

  <Panel label="Card and dialog">
    <Card class="bg-background">
      <CardHeader>
        <div class="flex items-center gap-3">
          <DuckIcon mood="happy" class="w-10" />
          <div>
            <CardTitle>{pondName || 'Untitled pond'}</CardTitle>
            <CardDescription>{notifications ? 'Notifications on' : 'Notifications off'} · {plan ?? 'No plan'}</CardDescription>
          </div>
        </div>
      </CardHeader>
      <CardContent class="text-body">Twelve ducks, three work orders, zero problems.</CardContent>
      <CardFooter>
        <Dialog>
          <DialogTrigger class={buttonVariants({ variant: 'destructive', size: 'sm' })}>Drain pond</DialogTrigger>
          <DialogContent>
            <DialogHeader>
              <DialogTitle>Drain the pond?</DialogTitle>
              <DialogDescription>The ducks will need somewhere else to swim. This can't be undone.</DialogDescription>
            </DialogHeader>
            <DialogFooter>
              <DialogClose class={buttonVariants({ variant: 'outline' })}>Keep it</DialogClose>
              <DialogClose class={buttonVariants({ variant: 'destructive' })}>Drain it</DialogClose>
            </DialogFooter>
          </DialogContent>
        </Dialog>
        <Button size="sm" variant="ghost">Open</Button>
      </CardFooter>
    </Card>
  </Panel>

  <Panel label="Drawer">
    <div class="flex flex-wrap gap-3">
      <Button variant="outline" size="sm" onclick={() => openDrawer('right')}>Open from the right</Button>
      <Button variant="outline" size="sm" onclick={() => openDrawer('bottom')}>Open from below</Button>
      <Button variant="outline" size="sm" onclick={() => openDrawer('right', false)}>Open beside the page</Button>
      <Button variant="ghost" size="sm" onclick={() => (clicksBehind += 1)}>Behind the drawer: {clicksBehind}</Button>
      <Link href="#behind-the-drawer">A link behind the drawer</Link>
    </div>
    <Drawer open={drawerOpen} side={drawerSide} modal={drawerModal} closeOnOutsidePress={drawerModal ? undefined : true} onOpenChange={(open) => (drawerOpen = open)}>
      <DrawerContent>
        <DrawerTitle>Pond 4</DrawerTitle>
        <DrawerDescription>Press Escape, use the close button or drag it away.</DrawerDescription>
        {#each pondTasks as task (task.id)}
          <p class="pt-4 text-body">{task.name}</p>
        {/each}
      </DrawerContent>
    </Drawer>
  </Panel>

  <Panel label="Collapsible">
    <Collapsible>
      <CollapsibleTrigger>What the ducks said</CollapsibleTrigger>
      <CollapsiblePanel>
        <p class="text-body">Quack, mostly. One of them asked about bread.</p>
      </CollapsiblePanel>
    </Collapsible>
  </Panel>

  <Panel label="Expandable prose">
    <Expandable>
      <Prose
        sanitizedHtml="<h3>Pond rules</h3><p>Feed the ducks <strong>before</strong> noon.</p><ul><li>No bread</li><li>No shouting</li></ul><p>Read <a href='#'>the long version</a> for the rest.</p><pre><code>quack --loud</code></pre><p>The pond closes at dusk.</p><p>Visitors sign in at the gate.</p>"
      />
    </Expandable>
  </Panel>

  <Panel label="Gantt" class="lg:col-span-2">
    <div class="flex flex-col gap-3">
      <Gantt
        label="Pond renovation schedule"
        lanes={pondLanes}
        tasks={pondTasks}
        now="2026-12-16T09:40"
        selectedId={selectedTask?.id ?? null}
        onTaskSelect={(task) => (selectedTask = selectedTask?.id === task.id ? null : task)}
      />
      <p class="text-sm text-muted-foreground">
        {#if selectedTask}
          Selected: <span class="font-semibold text-foreground">{selectedTask.name}</span>. In Phoenix this is a
          <code class="font-mono">live.pushEvent</code> call.
        {:else}
          Hover a task to trace its dependencies, or press one to select it. "Put up signs" is flagged: it starts
          before "Refill the pond" ends.
        {/if}
      </p>
    </div>
  </Panel>

  <Panel label="Gantt: a row per item, idle time folded, on hold, now" class="lg:col-span-2">
    <Gantt
      label="Running work"
      lanes={workLanes}
      tasks={workTasks}
      gaps={workGaps}
      now={workNow}
      slotMinutes={5}
      slotWidth={100}
      laneIcons={false}
      cornerLabel="UTC"
    />
  </Panel>

  <Panel label="Gantt: ended work, no now line, its own segment names" class="lg:col-span-2">
    <Gantt
      label="Ended work"
      lanes={workLanes}
      tasks={workTasks}
      gaps={workGaps}
      segmentLabels={{ 'on-hold': 'Blocked' }}
      slotMinutes={5}
      slotWidth={100}
      laneIcons={false}
      cornerLabel="UTC"
    />
  </Panel>

  <Panel label="Gantt: a real run, ended" class="lg:col-span-2">
    <Gantt
      label="Three postcards"
      lanes={endedLanes}
      tasks={endedTasks}
      slotMinutes={0.25}
      slotWidth={56}
      laneIcons={false}
      cornerLabel="UTC"
    />
  </Panel>

  <Panel label="Gantt: a real run, 40 seconds in" class="lg:col-span-2">
    <Gantt
      label="Six postcards"
      lanes={runningLanes}
      tasks={runningTasks}
      now={runningNow}
      slotMinutes={0.25}
      slotWidth={56}
      laneIcons={false}
      cornerLabel="UTC"
    />
  </Panel>
</div>
