export const meta = {
  name: 'verify-azure-stage5-6-guide',
  description: 'Verify the stage 5-6 Azure deployment guide from four independent angles before publishing it',
  phases: [
    { title: 'Verify', detail: 'Bicep compile, runtime behaviour, commands and ordering, docs facts' },
  ],
}

const DRAFT = args.draft
const SCR = args.scratch

const ISSUES = {
  type: 'object',
  properties: {
    issues: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          severity: { type: 'string', enum: ['blocker', 'wrong', 'improve'] },
          step: { type: 'string', description: 'Guide step id, e.g. 5.5' },
          problem: { type: 'string' },
          evidence: { type: 'string', description: 'Command output, doc URL + quote, or file:line that proves it' },
          fix: { type: 'string', description: 'Exact replacement text/value for the guide' },
        },
        required: ['severity', 'step', 'problem', 'evidence', 'fix'],
      },
    },
    verified: {
      type: 'array',
      items: { type: 'string' },
      description: 'Claims you checked and found correct, each with how you checked',
    },
  },
  required: ['issues', 'verified'],
}

const COMMON = `You are verifying a step-by-step Azure deployment guide before it is handed to someone learning Azure, who will follow it literally. Any wrong value, flag, property name or ordering mistake will cost them hours.

Draft guide: ${DRAFT} (read it fully first).
Repo: /Users/elkun/Desktop/Spotify-background (.NET 10 API in src/, Next.js 15 in web/, current Bicep in infra/main.bicep, API Dockerfile in src/API/Dockerfile).
Live Azure state: resource group spotify-background-job (location ukwest) holds cosmo-spotify (Cosmos, UK South, disableLocalAuth true, free tier) with database spotify / container app, and user-assigned identity id-spotify-api, deployed from the current infra/main.bicep (deployment name "main"). Resource providers Microsoft.App and Microsoft.ContainerRegistry are NotRegistered. The learner is subscription Owner. The Mac is Apple Silicon; Docker Desktop is installed (buildx 0.30) but not running.
A reference solution exists at ~/Desktop/spotify-azure-answer-key/infra/ (main.bicep, deploy.sh) and web/Dockerfile there. It is known to contain at least one wrong value (its AcrPull role id), so never treat it as ground truth; you may compare against it.

HARD RULES
- Azure is read-only for you. Allowed: az ... show / list / --help, az bicep build / lint, az provider show, az role definition list, az account show. Forbidden: provider register, any create/update/delete/set, deployment create or what-if, az acr login, anything that changes Azure.
- Do not edit anything in the repo or in the answer-key folder. Work only inside your scratch dir: ${SCR}/<your-lens>/ (create it).
- Never print secrets: do not run dotnet user-secrets list, and do not print values from src/API/appsettings.Development.json.
- Report only problems you have evidence for. A concern you could not prove goes in as severity "improve" with your reasoning. "blocker" = the step would fail or the app would not work; "wrong" = factually incorrect but would not stop them; "improve" = clearer/safer/better.
- Your final output is data for the author, not a message to the learner.`

const LENSES = [
  {
    key: 'bicep',
    prompt: `${COMMON}

YOUR LENS: does the Bicep the guide describes actually compile and validate?
1. In ${SCR}/bicep/, create stage5.bicep = the current infra/main.bicep plus EVERY Bicep addition/change the guide specifies for steps 5.2, 5.4, 5.5 and 5.8, written literally as the guide states them (names, API versions, properties, params, vars, outputs, dependsOn). Then stage6.bicep = stage5.bicep plus steps 6.1, 6.2 and 6.4 exactly as written.
2. Run az bicep build --file <f> --stdout > /dev/null and az bicep lint --file <f> on both. Every error and warning matters: report each with the code (BCPxxx / linter rule) and the fix the guide should say.
3. For every resource type@apiVersion in the guide, confirm the API version exists: az provider show -n <namespace> --query "resourceTypes[?resourceType=='<type>'].apiVersions" -o tsv (works even when the provider is unregistered).
4. Check specifically: symbolic names that clash with Bicep functions or existing symbols (the guide names a resource "environment"; the repo already has symbols cosmos, database, container, apiIdentity, dataContributor, apiCosmosAccess, developerCosmosAccess); generated name lengths and character rules (acrspotify+uniqueString, stspotify+uniqueString, kv-spotify-+take(...,10)); Container Apps probe limits (is failureThreshold 20 allowed? periodSeconds 3?) — check the Bicep type info / lint output and the az containerapp schema if available; whether dependsOn entries reference symbols that exist; whether outputs referencing api.properties.configuration.ingress.fqdn work; whether deleting the apiUrl output in 5.8 is consistent; whether the stage6 file still compiles after param spotifyClientSecret is removed.
5. Compare what-if implications by reasoning: in 5.2, would what-if also show modifications to cosmo-spotify because the existing template's Cosmos API version 2026-03-15 differs from the deployed state? (Do not run what-if.)
Put the final compiled-clean versions of both files in your scratch dir and list their paths in "verified".`,
  },
  {
    key: 'runtime',
    prompt: `${COMMON}

YOUR LENS: once deployed exactly as the guide says, will the API and the web app actually start and work in Azure Container Apps? Read the code, not just the guide.
1. Config binding: for every env var the guide sets (AZURE_CLIENT_ID, SpotifySettings__*, Cosmos__Endpoint, Frontend__BaseUrl, Frontend__AllowedOrigins__0, DataProtection__KeyRingBlobUri, DataProtection__KeyVaultKeyId) confirm the exact section/property names in src/Domain and src/API/Program.cs and src/Infrastructure/InfrastructureDI.cs, and that nothing else required at startup (ValidateOnStart, InitialiseCosmosAsync, CosmosClientFactory under managed identity, Sentry with empty DSN) is missing. Check what ASPNETCORE_ENVIRONMENT defaults to in the mcr aspnet:10.0 image and whether anything behaves badly in Production.
2. API cross-compile: copy Directory.Build.props, Directory.Packages.props, nuget.config and src/ into ${SCR}/runtime/api/ and run there: dotnet restore src/API/WebApi.csproj -a amd64 then dotnet publish src/API/WebApi.csproj -c Release -a amd64 --no-restore -o out. Confirm Docker's TARGETARCH spelling "amd64" is accepted and the output is framework-dependent (not self-contained) so it runs on the aspnet:10.0 runtime image. Report exact errors if any.
3. Web standalone build: copy web/ to ${SCR}/runtime/web/ EXCLUDING node_modules, .next, .certs, tsconfig.tsbuildinfo. Add output: "standalone" to next.config.ts in the copy. Run pnpm install --frozen-lockfile then API_PROXY_TARGET=http://spotify-api NODE_ENV=production pnpm build. Confirm .next/standalone/server.js exists, that public/ exists in the source (the guide's Dockerfile copies it), that the rewrite destination http://spotify-api/api/:path* is baked into .next/routes-manifest.json, and whether anything in the standalone output needs native modules (sharp, @next/swc) that would differ between the arm64 build host and linux/amd64 musl. Check the pnpm version pin (10.33.0) vs pnpm-lock.yaml lockfileVersion and any packageManager field. Check whether .env.development would leak into a production build (it sets API_PROXY_TARGET=https://localhost:7249).
4. Request path web -> API inside Container Apps: Next rewrite to http://spotify-api (internal ingress, allowInsecure true). With Program.cs as written (UseForwardedHeaders with cleared KnownNetworks, UseHttpsRedirection, UseHsts in non-Development, cookie SecurePolicy Always, SameSite Lax, CORS allowlist), will /api/auth/session, /api/auth/login (302 to Spotify) and later the OAuth callback + session cookie work through the proxy? Will UseHttpsRedirection redirect plain-http calls from the web app (does the container know an HTTPS port)? Does Container Apps envoy send X-Forwarded-Proto/Host and what does the API see?
5. Data Protection in stage 6: with Azure.Extensions.AspNetCore.DataProtection.Blobs 1.5.4 and .Keys 1.6.4 (see Directory.Packages.props) and Program.cs: is a versionless Key Vault key URI (keyRingKey.properties.keyUri) supported? Is the role "Key Vault Crypto Service Encryption User" (dataActions keys/read, wrap, unwrap) enough? Is the keys.xml blob created at application startup (DataProtectionHostedService preloading the key ring) or only on first Protect call — this decides whether the guide's 6.5 check works before anyone logs in. Do the two stage-5 warnings the guide quotes ("Storing keys in a directory ... may not be persisted", "No XML encryptor configured") really get logged at startup in Production, and with what exact wording? Look at the package DLLs in ~/.nuget/packages if useful, or Microsoft docs/source.
6. Probes: is GET /health anonymous and cheap, and does Kestrel only start listening after InitialiseCosmosAsync completes (so a startup probe is needed)?`,
  },
  {
    key: 'commands',
    prompt: `${COMMON}

YOUR LENS: every shell command, flag and the ORDER of steps, walked from the live state above as if you were the learner.
1. For each az / docker / git / curl / dotnet command in the draft, confirm the subcommand and every flag exist and do what the guide says, using --help (e.g. az provider register --wait; az acr repository show-tags; az containerapp env show; az containerapp logs show --type console|system --tail --follow; az containerapp revision list / restart --revision; az keyvault secret set/show --output none; az storage blob list/download --auth-mode login -f; az deployment group show -n main --query properties.outputs.X.value; docker buildx build --platform --push -f -t --build-arg). If the containerapp extension is missing, az extension add --name containerapp is allowed (the learner does it in 5.1 anyway). Also check the --query JMESPath expressions are valid for the actual resource shapes (e.g. az acr list ... [0].name, az containerapp env show ... properties.defaultDomain).
2. Check the dotnet user-secrets list output format really is "Key = Value" so the sed extraction in the "every new terminal" block works (run it ONLY as: dotnet user-secrets list --project src/API | sed 's/=.*/= <redacted>/' — never print values).
3. Walk the sequence 5.1 -> 6.5 in order and find anything that would fail or confuse: a variable used before it is set or lost in a new terminal (API_TAG, WEB_TAG, API_URL, WEB_URL, KV, ST); the deployment name "main" (az deployment group create without --name uses the template file name — confirm); parameters required by the template at a step but missing from that step's command; a step that deploys an app before its image exists; role assignments used before they propagate; git commits that would include unintended files; the 5.3 commit containing Bicep for a registry that the image push needs; az acr login needing Docker running; what happens on the 6.4 deploy when the secret changes from value to keyVaultUrl; whether removing spotifyClientSecret but still passing other params is consistent.
4. Check the guide's claim that the learner (subscription Owner) can az acr login and docker push to a new Basic registry with adminUserEnabled false — which role grants push, and does the default role-assignment mode for a new registry change that?
5. Check the curl checks: does curl -w '%{redirect_url}' print the Location of a 302 without following it? Does curl -i $API_URL/health after 5.8 fail fast or hang (is -m 10 enough)? macOS open command fine.
Return concrete fixes: exact replacement commands.`,
  },
  {
    key: 'docs',
    prompt: `${COMMON}

YOUR LENS: check the guide's factual claims about Azure against official documentation. Use the Microsoft Learn MCP tools (load them via ToolSearch: "select:mcp__plugin_microsoft-docs_microsoft-learn__microsoft_docs_search,mcp__plugin_microsoft-docs_microsoft-learn__microsoft_docs_fetch") and quote the doc text + URL as evidence. Claims to check:
1. Container Apps: apps in the same environment reach each other at http://<app-name>; with INTERNAL ingress and allowInsecure false, plain-http calls get redirected to HTTPS (so allowInsecure true is needed for the guide's design).
2. Container Apps health probes: allowed ranges for periodSeconds, failureThreshold (is 20 allowed?), initialDelaySeconds; Startup and Liveness probe types.
3. Container Apps Key Vault secret references: secret { name, keyVaultUrl, identity: <user-assigned identity resource id> }; the identity needs Key Vault Secrets User; the secret must exist at deploy time; versionless URL behaviour; can an existing value-type secret be switched to a keyVaultUrl in place.
4. Container Apps registries with a user-assigned identity { server, identity: <resource id> } and AcrPull; role propagation delays.
5. Workload-profiles environment with a Consumption profile: scale to zero, cpu 0.25 / memory 0.5Gi valid combination; how long environment creation takes; defaultDomain format and app FQDN = <app>.<defaultDomain> for external apps (and what it is for internal apps).
6. Azure Container Registry: does subscription Owner (or Contributor) include push/pull via az acr login with Entra auth for a newly created registry? What is the default role-assignment mode ("RBAC Registry Permissions" vs "RBAC Registry + ABAC Repository Permissions") for new registries, and does it change which roles can push? Basic SKU price.
7. Log Analytics: workspaceCapping dailyQuotaGb minimum/allowed values; PerGB2018 with 30-day retention free; free 5 GB claim.
8. Key Vault RBAC: built-in role "Key Vault Crypto Service Encryption User" permissions; whether creating keys via ARM/Bicep (Microsoft.KeyVault/vaults/keys) needs only control-plane permission (Owner) on an RBAC vault; soft-delete retention 7 days and name reuse after deleting a vault; purge protection is irreversible.
9. ASP.NET Core Data Protection with Azure Blob + Key Vault (PersistKeysToAzureBlobStorage(Uri, TokenCredential), ProtectKeysWithAzureKeyVault(Uri, TokenCredential)): required permissions, versionless key id support, blob URI format.
10. Storage account with allowSharedKeyAccess false: can Bicep/ARM still create the blob container; does az storage blob list/download --auth-mode login work with Storage Blob Data Reader; role id of Storage Blob Data Reader.
11. ARM what-if: will a template that re-declares existing Cosmos resources show noise/modify entries, and is that expected?
For each claim say correct / incorrect / partly, with the doc quote.`,
  },
]

phase('Verify')
const results = await parallel(LENSES.map(l => () =>
  agent(l.prompt, { label: `verify:${l.key}`, phase: 'Verify', schema: ISSUES })
    .then(r => r ? { lens: l.key, ...r } : null)
))

return results.filter(Boolean)
