<script lang="ts">
  let { missing, href }: { missing: string; href: string } = $props()
</script>

<p class="rounded-xl border-2 border-dashed border-sand-300 p-5 text-center text-[0.9375rem] text-muted-foreground">
  Not on this page yet: {missing}.
  <a {href} class="font-semibold underline decoration-brand decoration-2 underline-offset-4">Open today's page</a>
</p>
