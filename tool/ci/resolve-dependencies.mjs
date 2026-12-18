import { appendFileSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';

class DependencyResolutionError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

function wildcardPattern(pattern) {
  return new RegExp(`^${pattern.split('*')
    .map(part => part.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('.*')}$`, 'u');
}

export function checkRuntimeLocks(readJson) {
  const runtime = readJson('native/prebuilt.lock.json');
  const data = readJson('third_party/data.lock.json');
  const missing = [
    ['native/prebuilt.lock.json: imeRuntime', runtime.imeRuntime],
    ['third_party/data.lock.json: zinniaTomoe.binaryPackage', data.zinniaTomoe?.binaryPackage],
    ['third_party/data.lock.json: rime.dataPackage', data.rime?.dataPackage],
  ].filter(([, entry]) => !entry?.url || !/^https:\/\//i.test(entry.url) ||
    !/^[a-f0-9]{64}$/i.test(entry.sha256 ?? '') || !Number.isSafeInteger(entry.size) || entry.size <= 0);
  if (missing.length) throw new Error(`Clean-runner packages are not configured: ${missing.map(([name]) => name).join('; ')}. Publish/configure existing verified packages; CI will not rebuild IMEs or copy a developer .kfe.`);
}

// A partial rerun keeps artifacts from jobs that already passed. The run's
// latest attempt is not necessarily the one recorded in their manifests.
async function artifactAttempt(base, run, artifact, get) {
  if (run.run_attempt === 1) return 1;
  const uploaded = Date.parse(artifact.created_at);
  for (let n = run.run_attempt; n >= 1; n--) {
    const attempt = n === run.run_attempt ? run : await get(`${base}/runs/${run.id}/attempts/${n}`);
    const started = Date.parse(attempt.run_started_at);
    if (attempt.id !== run.id || attempt.head_sha !== run.head_sha || attempt.run_attempt !== n ||
        !Number.isFinite(started) || !Number.isFinite(uploaded)) break;
    if (uploaded >= started) return n;
  }
  throw new Error(`Cannot identify the build attempt for artifact ${artifact.id} in run ${run.id}.`);
}

export async function resolveComponent(spec, get, override) {
  if (!/^[A-Za-z0-9][A-Za-z0-9-]*\/[A-Za-z0-9_][A-Za-z0-9_.-]*$/.test(spec.repository) ||
      !/^[A-Za-z0-9_.-]+\.ya?ml$/.test(spec.workflow) ||
      typeof spec.branch !== 'string' || !spec.branch || typeof spec.artifact !== 'string' || !spec.artifact) {
    throw new Error('Invalid dependency repository/workflow/branch/artifact configuration.');
  }
  const base = `/repos/${spec.repository}/actions`;
  const requested = override || spec.runId;
  if (requested && !/^[1-9]\d*$/.test(String(requested))) throw new Error('Run ID must be a positive integer.');
  const run = requested
    ? await get(`${base}/runs/${requested}`)
    : (await get(`${base}/workflows/${spec.workflow}/runs?branch=${encodeURIComponent(spec.branch)}&status=success&per_page=50`))
      .workflow_runs.find(value => ['push', 'workflow_dispatch'].includes(value.event));
  if (!run) throw new DependencyResolutionError('no-successful-build',
    `No successful build for ${spec.repository}@${spec.branch}; build the dependency first.`);
  if (run.status !== 'completed' || run.conclusion !== 'success' ||
      !['push', 'workflow_dispatch'].includes(run.event) || run.head_branch !== spec.branch ||
      run.head_repository?.full_name !== spec.repository ||
      run.path?.split('@')[0] !== `.github/workflows/${spec.workflow}` ||
      !/^[a-f0-9]{40}$/i.test(run.head_sha)) {
    throw new Error(`Dependency run ${run.id} is not a successful trusted branch build of ${spec.repository}.`);
  }
  const { artifacts } = await get(`${base}/runs/${run.id}/artifacts?per_page=100`);
  const artifactPattern = wildcardPattern(spec.artifact);
  const matches = artifacts.filter(value => artifactPattern.test(value.name));
  if (matches.length !== 1 || matches[0].expired ||
      !Number.isFinite(Date.parse(matches[0].expires_at)) || Date.parse(matches[0].expires_at) <= Date.now()) {
    throw new DependencyResolutionError('artifact-unavailable',
      `Artifact ${spec.artifact} is missing/expired in run ${run.id}; rebuild the dependency. No older build will be substituted.`);
  }
  const runAttempt = await artifactAttempt(base, run, matches[0], get);
  return { source: 'actions', repository: spec.repository, branch: spec.branch, workflow: spec.workflow,
    runId: String(run.id), commit: run.head_sha, runAttempt: String(runAttempt),
    artifactId: String(matches[0].id), artifactName: matches[0].name, url: run.html_url };
}

export async function resolveReleaseFallback(spec, get) {
  const assetPatternText = spec.releaseFallback?.asset;
  if (typeof assetPatternText !== 'string' || !assetPatternText) {
    throw new Error(`Release fallback is not configured for ${spec.repository}.`);
  }
  const releases = await get(`/repos/${spec.repository}/releases?per_page=50`);
  if (!Array.isArray(releases)) throw new Error(`Invalid Releases response for ${spec.repository}.`);
  const assetPattern = wildcardPattern(assetPatternText);
  for (const release of releases) {
    if (release.draft) continue;
    const matches = Array.isArray(release.assets)
      ? release.assets.filter(value => assetPattern.test(value.name)) : [];
    if (matches.length > 1) {
      throw new Error(`Release ${release.tag_name} contains multiple assets matching ${assetPatternText}.`);
    }
    if (!matches.length) continue;
    const asset = matches[0];
    const digest = /^sha256:([a-f0-9]{64})$/i.exec(asset.digest ?? '');
    if (!Number.isSafeInteger(release.id) || release.id <= 0 ||
        typeof release.tag_name !== 'string' || !release.tag_name ||
        !Number.isSafeInteger(asset.id) || asset.id <= 0 || asset.state !== 'uploaded' ||
        !Number.isSafeInteger(asset.size) || asset.size <= 0 || !digest) {
      throw new Error(`Release asset ${asset.name} has incomplete identity or SHA-256 metadata.`);
    }
    return { source: 'release', repository: spec.repository, branch: spec.branch,
      workflow: spec.workflow, releaseId: String(release.id), releaseTag: release.tag_name,
      assetId: String(asset.id), assetName: asset.name, assetSize: asset.size,
      assetSha256: digest[1].toUpperCase(), url: release.html_url };
  }
  throw new Error(`No published Release asset matching ${assetPatternText} exists for ${spec.repository}.`);
}

export async function resolveComponentForPackaging(spec, get, override) {
  try {
    return await resolveComponent(spec, get, override);
  } catch (error) {
    const explicitlyPinned = Boolean(override || spec.runId);
    if (explicitlyPinned || !spec.releaseFallback ||
        !['no-successful-build', 'artifact-unavailable'].includes(error?.code)) throw error;
    return resolveReleaseFallback(spec, get);
  }
}

export async function selectDependencies(config, get, target, env = {}) {
  const platform = config.show.targets[target];
  if (!platform?.artifact || !platform.entryPoint) throw new Error(`Unsupported Show target: ${target}`);
  const show = resolveComponent({ ...config.show, artifact: platform.artifact }, get, env.SHOW_RUN_ID);
  if (target !== 'windows-x64') return { show: { ...await show, target } };
  const [windowsShow, helper] = await Promise.all([
    show, resolveComponentForPackaging(config.helper, get, env.HELPER_RUN_ID),
  ]);
  return { show: { ...windowsShow, target }, helper };
}

async function main() {
  const { values: { target } } = parseArgs({
    options: { target: { type: 'string', default: 'windows-x64' } },
  });
  const readJson = path => JSON.parse(readFileSync(path, 'utf8').replace(/^\uFEFF/, ''));
  if (target === 'windows-x64') checkRuntimeLocks(readJson);
  const config = readJson('config/actions-dependencies.json');
  if (config.schemaVersion !== 1) throw new Error('Unsupported actions dependency schema.');
  const token = process.env.GH_TOKEN;
  if (!token) throw new Error('An Actions read token is required.');
  const get = async path => {
    const response = await fetch(`https://api.github.com${path}`, {
      headers: { Accept: 'application/vnd.github+json', Authorization: `Bearer ${token}`,
        'X-GitHub-Api-Version': '2022-11-28' }, signal: AbortSignal.timeout(30000),
    });
    if (!response.ok) throw new Error(`GitHub API ${response.status} for ${path}. Check Actions read access; private cross-repository artifacts require DEPENDENCY_ARTIFACTS_TOKEN.`);
    return response.json();
  };
  const selected = await selectDependencies(config, get, target, process.env);
  mkdirSync('build/actions-test', { recursive: true });
  writeFileSync('build/actions-test/dependencies.json', `${JSON.stringify({ schemaVersion: 1, ...selected }, null, 2)}\n`);
  for (const [key, value] of Object.entries(selected)) {
    if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `${key}=${JSON.stringify(value)}\n`);
    else console.log(`${key}: ${value.artifactName ?? value.assetName} (${value.url})`);
  }
  if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY,
    `## Selected prebuilt dependencies\n\n${Object.values(selected).map(value => value.source === 'release'
      ? `- ${value.repository}: [Release ${value.releaseTag}](${value.url}), asset \`${value.assetName}\``
      : `- ${value.repository}: [run ${value.runId}](${value.url}), attempt ${value.runAttempt}, commit \`${value.commit}\``).join('\n')}\n`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(error => { console.error(error.message); process.exitCode = 1; });
}
