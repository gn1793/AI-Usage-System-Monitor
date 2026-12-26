#!/usr/bin/env python3
"""Portable JSONL metrics collector. Linux /proc and NVIDIA NVML; other OS GPU-only when available.
System metrics use standard libraries; GPU metrics require pynvml (nvidia-ml-py).
"""
import glob, json, math, os, platform, queue, re, select, subprocess, sys, threading, time
from datetime import datetime, timezone

VERSION=1
UUID = r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'
MAX_ROWS = 64

def emit(obj):
    # The Swift reader accepts lines strictly below 100,000 bytes. Trim
    # display rows only; watch_results are independent OS observations.
    while True:
        line = json.dumps(obj, ensure_ascii=False, separators=(',', ':'), allow_nan=False)
        if len(line.encode()) < 100000:
            break
        obj['partial'] = True
        slurm = obj.get('slurm') or {}
        candidates = [(slurm, 'jobs'), (obj.get('cpu', {}), 'logical_core_usage')]
        candidates.extend((gpu, key) for gpu in obj.get('gpus', []) for key in ('processes', 'mig'))
        group, key = max(candidates, key=lambda item: len(item[0].get(item[1], [])))
        if group.get(key):
            group[key] = group[key][:len(group[key]) // 2]
            if key == 'jobs':
                group['partial'] = True
            elif key == 'processes':
                group['processes_partial'] = True
            elif key == 'mig':
                group['mig_status'] = 'partial'
                group.pop('mig_weighted_utilization_percent', None)
        elif obj.get('gpus'):
            obj['gpus'] = obj['gpus'][:len(obj['gpus']) // 2]
        else:
            line = json.dumps(dict(protocol_version=VERSION, type='error', message='snapshot too large'))
            break
    sys.stdout.write(line + '\n')
    sys.stdout.flush()

def read_file(path):
    try:
        with open(path,'r') as f:return f.read()
    except (OSError,UnicodeError): return None

def linux_cpu():
    s=read_file('/proc/stat')
    if not s:return None
    rows={}
    for line in s.splitlines():
        parts=line.split()
        if not parts or not parts[0].startswith('cpu'):continue
        try:
            vals=list(map(int,parts[1:]))
            # guest/guest_nice are already included in user/nice
            total=sum(vals[:8]);idle=vals[3]+(vals[4] if len(vals)>4 else 0)
            rows[parts[0]]=(total,idle)
        except (ValueError,IndexError): pass
    return rows

def cpu_rates(old,new):
    if not old or not new:return None,[]
    def rate(key):
        if key not in old or key not in new:return None
        t=new[key][0]-old[key][0];i=new[key][1]-old[key][1]
        return 100 * (t - i) / t if t > 0 and 0 <= i <= t else None
    keys=sorted((k for k in new if k!='cpu'),key=lambda k:int(k[3:]) if k[3:].isdigit() else 999999)
    return rate('cpu'),[rate(k) for k in keys]

def linux_ram():
    s=read_file('/proc/meminfo')
    if not s:return None
    d={}
    for ln in s.splitlines():
        try:
            k,v=ln.split(':',1);d[k]=int(v.split()[0])*1024
        except (ValueError,IndexError):continue
    total=d.get('MemTotal');available=d.get('MemAvailable',d.get('MemFree'))
    if not total or available is None or not 0 <= available <= total:return None
    return dict(total_bytes=total,used_bytes=total-available,available_bytes=available)

def cpu_name():
    if platform.system()!='Linux':return platform.processor() or platform.machine()
    s=read_file('/proc/cpuinfo') or ''
    for line in s.splitlines():
        if line.startswith(('model name','Hardware','Processor')) and ':' in line:
            return line.split(':',1)[1].strip()
    return platform.processor() or platform.machine()

class CPUTemperatureSampler:
    def __init__(self):
        self.sensors = []
        self.next_discovery = 0

    def read(self):
        now = time.monotonic()
        if now >= self.next_discovery:
            candidates = []
            for path in glob.glob('/sys/class/hwmon/hwmon*'):
                chip = (read_file(path+'/name') or '').strip()
                if chip not in ('k10temp', 'coretemp', 'zenpower'):
                    continue
                for sensor in glob.glob(path+'/temp*_input'):
                    label = (read_file(sensor.replace('_input', '_label')) or '').strip().lower()
                    priority = 2 if 'package' in label or 'tdie' in label else 1 if 'tctl' in label or not label else 0
                    if priority:
                        candidates.append((priority, sensor))
            best = max((priority for priority, _ in candidates), default=0)
            self.sensors = [sensor for priority, sensor in candidates if priority == best]
            self.next_discovery = now + 60
        values = []
        for sensor in self.sensors:
            try:
                value = float((read_file(sensor) or '').strip()) / 1000
                if -20 < value < 130:
                    values.append(value)
            except ValueError:
                pass
        return max(values) if values else None


def configuration(command):
    kind = command.get('kind')
    watches = command.get('watches', [])
    slurm_user = command.get('slurm_user')
    if 'slurm_user' in command and (kind != 'workstation' or not isinstance(slurm_user, str)
                                    or not re.fullmatch(r'[a-zA-Z_][a-zA-Z0-9_.-]{0,63}', slurm_user)):
        raise ValueError
    if (kind not in ('desktop', 'workstation') or not isinstance(watches, list)
            or len(watches) > 128 or (kind != 'desktop' and watches)):
        raise ValueError
    targets = {}
    for watch in watches:
        if not isinstance(watch, dict):
            raise ValueError
        pid, start, boot = watch['pid'], watch['starttime'], watch['boot_id']
        if (type(pid) is not int or not 0 < pid < 2 ** 31
                or type(start) is not int or not 0 <= start < 2 ** 63
                or not isinstance(boot, str) or not re.fullmatch(UUID, boot)):
            raise ValueError
        targets[(pid, start, boot)] = dict(pid=pid, starttime=start, boot_id=boot)
    return kind, list(targets.values()), slurm_user


def process_stat(pid):
    # Field 2 (comm) can contain spaces, parentheses, and even newlines.
    with open('/proc/%d/stat' % pid, 'rb') as file:
        prefix, close, tail = file.read().rpartition(b')')
    if not close or not prefix.startswith(b'%d (' % pid):
        raise ValueError
    fields = tail.split()  # fields 3 onwards
    return int(fields[1]), int(fields[19])


def process_name(executable, arguments):
    """Return a basename/module and whether a shell script was identified.

    Only parse known interpreter options before the script. Never search
    arbitrary arguments for something that looks like a file name.
    """
    binary = os.path.basename(executable)
    if not re.fullmatch(r'[\w][\w.+-]{0,95}', binary):
        return None, False
    python = re.fullmatch(r'(?:python|pypy)(?:\d+(?:\.\d+)?)?', binary)
    shell = binary in ('bash', 'sh', 'dash', 'zsh', 'ksh')
    if not (python or shell):
        return binary, False
    options = r'-[bBdEiIOPqRsSuvVx]+' if python else r'-[aefhinptuvxBEHPT]+'
    for index, arg in enumerate(arguments):
        if re.fullmatch(options, arg):
            continue
        if python and arg == '-m':
            if index + 1 < len(arguments):
                module = arguments[index + 1]
                if len(module) <= 96 and re.fullmatch(r'[a-zA-Z_]\w*(?:\.[a-zA-Z_]\w*)*', module):
                    return module, False
            break
        if arg == '--' and index + 1 < len(arguments):
            arg = arguments[index + 1]
        if arg.startswith('-') or not re.fullmatch(r'[\w./+-]+', arg):
            break
        filename = os.path.basename(arg)
        suffix = r'\.pyw?' if python else r'\.(?:sh|bash|zsh|ksh)'
        if len(filename) <= 96 and re.fullmatch(r'[\w][\w.+-]*' + suffix, filename):
            return filename, shell
        break
    return binary, False


def owned(root):
    uid = os.getuid()
    if os.stat(root).st_uid != uid:
        return False
    # Non-dumpable tasks may have a root-owned proc directory. Check the
    # actual real and effective UIDs before reading any names or arguments.
    with open(root + '/status', 'rb') as status:
        for line in status:
            if line.startswith(b'Uid:'):
                return [int(value) for value in line.split()[1:3]] == [uid, uid]
    raise ValueError


def owned_process(pid):
    root = '/proc/%d' % pid
    if not owned(root):
        return None
    parent, start = process_stat(pid)
    executable = os.readlink(root + '/exe')
    with open(root + '/cmdline', 'rb') as file:
        # Ignore any incomplete argument at the read boundary.
        args = file.read(4096).split(b'\0')[1:-1]
    name, script = process_name(executable, [arg.decode(errors='replace') for arg in args])
    if os.stat(root).st_uid != os.getuid() or process_stat(pid) != (parent, start):
        raise ValueError
    return parent, start, name, script


def parent_script(parent, start):
    for _ in range(3):
        if parent <= 1:
            break
        try:
            info = owned_process(parent)
        except (OSError, ValueError, IndexError):
            break
        if not info or info[1] > start:
            break
        parent, start, name, script = info
        if script:
            return name
        # Only traverse known launchers, never ambiguous shell invocations.
        if name not in ('env', 'nohup', 'timeout', 'nice', 'time'):
            break
    return None


class ProcessSampler:
    def __init__(self):
        self.boot_id = None
        try:
            # NVML reports host PIDs. A private PID namespace can reuse
            # the same numbers for unrelated tasks. Require Linux's initial
            # PID namespace (PROC_PID_INIT_INO) and matching procfs view.
            if (os.stat('/proc/self/ns/pid').st_ino != 0xEFFFFFFC
                    or os.readlink('/proc/self') != str(os.getpid())):
                return
            self.ticks = os.sysconf('SC_CLK_TCK')
            self.uptime = float((read_file('/proc/uptime') or '').split()[0])
            boot = (read_file('/proc/sys/kernel/random/boot_id') or '').strip()
            if self.ticks > 0 and math.isfinite(self.uptime) and re.fullmatch(UUID, boot):
                self.boot_id = boot.lower()
        except (OSError, ValueError, IndexError):
            pass

    def processes(self, nv, handle):
        if not self.boot_id:
            return {}
        try:
            pids = {item.pid for item in nv.nvmlDeviceGetComputeRunningProcesses(handle)}
        except Exception:
            return {}
        rows, partial = [], False
        for pid in sorted(pids):
            if len(rows) == MAX_ROWS:
                partial = True
                break
            try:
                info = owned_process(pid)
                if not info:  # another account
                    continue
                parent, start, name, _ = info
                elapsed = self.uptime - start / self.ticks
                if elapsed < 0:
                    raise ValueError
                rows.append(dict(pid=pid, starttime=start, name=name or 'PID %d' % pid,
                                 parent_name=parent_script(parent, start), elapsed_seconds=int(elapsed)))
            except (OSError, ValueError, IndexError):
                partial = True
        if partial and not rows:
            return {}
        return dict(processes=rows, processes_partial=partial)

    def observe(self, target):
        if self.boot_id != target['boot_id'].lower():
            return 'unknown'
        pid = target['pid']
        try:
            if not owned('/proc/%d' % pid):
                return 'unknown'
            _, start = process_stat(pid)
            return 'alive' if start == target['starttime'] else 'exited'
        except FileNotFoundError:
            # hidepid mounts can mask permission errors as ENOENT. Signal
            # zero sends no signal and only checks for kernel PID existence.
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return 'exited'
            except OSError:
                pass
        except (OSError, ValueError, IndexError):
            pass
        return 'unknown'


def parse_jobs(output, own_user=None):
    jobs, assignments = [], {}
    running = pending = 0
    partial = False
    for line in output.splitlines():
        if not line.strip():
            continue
        job_id, user, state, elapsed, reason, resources, name = (v.strip() for v in line.split('|', 6))
        if not re.fullmatch(r'\d[\d_+.-]*', job_id) or not re.fullmatch('[A-Z_]+', state):
            raise ValueError
        if state == 'RUNNING':
            running += 1
            # Generic GPU counts, profile names and device indices are
            # not evidence of ownership. Only accept an exact MIG UUID
            # in the running job's allocated GPU resources.
            for resource in resources.split(','):
                match = re.fullmatch(r'gres/gpu:(MIG-(?:' + UUID + r'|GPU-' + UUID + r'/\d+/\d+))=1', resource)
                if match:
                    uuid = match[1]
                    if user and user == own_user:
                        assignments.setdefault(uuid, 'mine')
                    else:
                        assignments[uuid] = 'allocated'
        elif state == 'PENDING':
            pending += 1
        if len(jobs) >= MAX_ROWS:
            partial = True
            continue
        user = ''.join(c for c in user if c.isprintable())
        name = ''.join(c for c in name if c.isprintable())
        reason = ''.join(c for c in reason if c.isprintable()) if state == 'PENDING' else ''
        partial |= len(user) > 96 or len(name) > 96 or len(reason) > 96 or len(elapsed) > 32
        jobs.append(dict(id=job_id, user=user[:96] or None, state=state, elapsed=elapsed[:32],
                         reason=reason[:96] or None, name=name[:96] or job_id))
    return (dict(status='ok', jobs=jobs, partial=partial, running=running, pending=pending,
                 updated_at=time.time()), assignments)


def login_username():
    import pwd
    return pwd.getpwuid(os.getuid()).pw_name


def query_jobs(slurm_user=None):
    try:
        # Slurm -O accepts Field:size<suffix>. Zero preserves the whole
        # value. Keep Name last so a user-provided '|' remains part of it.
        result = subprocess.run(
            ['squeue', '-a', '--noheader', '--array',
             '--Format=JobArrayId:0|,UserName:0|,State:0|,TimeUsed:0|,Reason:0|,tres-alloc:0|,Name:0'],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            timeout=3, check=True)
        # Some installations report access/format issues only on stderr.
        # Never interpret an error as an empty queue or transmit its text.
        if result.stderr.strip():
            return dict(status='unavailable'), {}
        # The configured identity is only for identifying personal MIG allocations.
        return parse_jobs(result.stdout.decode(errors='replace'), slurm_user or optional(login_username))
    except FileNotFoundError:
        return dict(status='unsupported'), {}
    except (OSError, subprocess.SubprocessError, ValueError):
        return dict(status='unavailable'), {}


class Slurm:
    """One background request on demand. Never run squeue in the sample loop."""
    cache_seconds = 15
    # A visible card refreshes every 30 s. Allow time for the query and SSH.
    stale_seconds = 35

    def __init__(self, user=None):
        self.user = user
        self.result = None
        self._assignments = {}
        self.started = -math.inf
        self.pending = None

    @property
    def assignments(self):
        if self.pending is not None or time.monotonic() - self.started >= self.cache_seconds:
            return {}
        return self._assignments

    def snapshot(self):
        # Keep the last query time visible even after its short cache expires.
        data = dict(self.result)
        if data['status'] == 'ok' and (self.pending is not None or time.monotonic() - self.started >= self.stale_seconds):
            data['status'] = 'stale'
        return data

    def request(self, explicit=False):
        now = time.monotonic()
        if self.pending is not None or now - self.started < (2 if explicit else self.cache_seconds):
            return
        self.started = now
        self.pending = queue.Queue()
        self._assignments.clear()
        if not self.result:
            self.result = dict(status='loading')
        threading.Thread(target=lambda: self.pending.put(query_jobs(self.user)), daemon=True).start()

    def poll(self):
        if self.pending is None:
            return False
        try:
            result, self._assignments = self.pending.get_nowait()
        except queue.Empty:
            return False
        self.pending = None
        if result['status'] != 'ok' and self.result.get('updated_at'):
            result = dict(self.result, status=result['status'])
        self.result = result
        return True


def optional(fn):
    try:
        return fn()
    except Exception:
        return None


def nvml_text(value):
    return value.decode(errors='replace') if isinstance(value, bytes) else str(value)


def memory_bytes(value):
    # Exclude NVML's unsigned unavailable sentinel before Swift decodes
    # the optional Int64. One unavailable reading must not lose the host.
    return value if type(value) is int and 0 <= value < 2 ** 63 else None


def gpu_metric(value, low=0, high=100):
    return value if type(value) in (int, float) and low <= value <= high else None


def device_metrics(nv, handle):
    # Read each device independently. A missing MIG reading must stay unknown
    # even if the physical card reports that metric.
    memory = optional(lambda: nv.nvmlDeviceGetMemoryInfo(handle))
    usage = optional(lambda: nv.nvmlDeviceGetUtilizationRates(handle).gpu)
    degrees = optional(lambda: nv.nvmlDeviceGetTemperature(handle, nv.NVML_TEMPERATURE_GPU))
    return dict(memory_used_bytes=memory_bytes(getattr(memory, 'used', None)),
                memory_free_bytes=memory_bytes(getattr(memory, 'free', None)),
                memory_total_bytes=memory_bytes(getattr(memory, 'total', None)),
                utilization_percent=gpu_metric(usage), temperature_c=gpu_metric(degrees, -20, 150))


class GPM:
    """Use two consecutive NVML counter samples per device, without sleeping in the SSH loop."""
    def __init__(self):
        self.samples = {}
        self.active = set()
        self.warming = False

    def measure(self, nv, handle, uuid, metric):
        # Only called if the ordinary utilization API has no usable reading.
        now = time.monotonic()
        old = self.samples.get(uuid)
        self.active.add(uuid)
        if old and now - old[0] <= 0.1:
            # Slurm may trigger another snapshot before the counters refresh.
            self.warming |= old[2] is None
            return old[2]
        sample = None
        try:
            if not old and nv.nvmlGpmQueryDeviceSupport(handle).isSupportedDevice != 1:
                return None
            sample = nv.nvmlGpmSampleAlloc()
            nv.nvmlGpmSampleGet(handle, sample)
            value = None
            if old:
                data = nv.c_nvmlGpmMetricsGet_t()
                data.version = nv.NVML_GPM_METRICS_GET_VERSION
                data.numMetrics = 1
                data.sample1, data.sample2 = old[1], sample
                data.metrics[0].metricId = getattr(nv, metric)
                nv.nvmlGpmMetricsGet(data)
                if data.metrics[0].nvmlReturn == 0:
                    value = gpu_metric(data.metrics[0].value)
            else:
                self.warming = True
            self.samples[uuid] = (now, sample, value)
            return value
        except Exception:
            # GPM is optional and may be absent or denied by this driver.
            self.samples.pop(uuid, None)
            if sample is not None:
                optional(lambda: nv.nvmlGpmSampleFree(sample))
            return None
        finally:
            if old:
                optional(lambda: nv.nvmlGpmSampleFree(old[1]))

    def finish(self, nv):
        # Discard counters if an instance disappeared or direct sampling resumed.
        for uuid in self.samples.keys() - self.active:
            _, sample, _ = self.samples.pop(uuid)
            optional(lambda: nv.nvmlGpmSampleFree(sample))
        self.active.clear()


DCGM_ACTIVITY = re.compile(
    r'DCGM_FI_PROF_GR_ENGINE_(?:ACTIVE|UTIL_RATIO)\{(.*)\}\s+(\S+)(?:\s+(\d+))?', re.I)
DCGM_LABEL = re.compile(r'\s*([:\w]+)\s*=\s*"((?:[^"\\]|\\.)*)"\s*(?:,|$)')


def dcgm_activity(text):
    """Keep only unambiguous instance measurements. Never send exporter labels over SSH."""
    values = {}
    for line in text.splitlines():
        if len(line) > 16384:
            continue
        match = DCGM_ACTIVITY.fullmatch(line.strip())
        if not match:
            continue
        raw, value, timestamp = match.groups()
        labels, pos = {}, 0
        while pos < len(raw):
            pair = DCGM_LABEL.match(raw, pos)
            if not pair or pair[1] in labels:
                break
            labels[pair[1]] = pair[2]
            pos = pair.end()
        if pos != len(raw):
            continue
        uuid = labels.get('UUID') or labels.get('uuid', '')
        if not uuid.startswith(('GPU-', 'MIG-')) or labels.get('uuid', uuid) != uuid:
            continue
        try:
            # Prometheus text timestamps, when present, are milliseconds since the epoch.
            if timestamp and abs(time.time() - int(timestamp) / 1000) > 35:
                continue
            gi = int(labels['GPU_I_ID']) if 'GPU_I_ID' in labels else None
            ci = int(labels['GPU_CI_ID']) if 'GPU_CI_ID' in labels else None
            fraction = gpu_metric(float(value), 0, 1)
        except (ValueError, OverflowError):
            continue
        if fraction is None or (gi is None and (uuid.startswith('GPU-') or ci is not None)):
            continue
        key = (uuid, gi, ci)
        # A metric can be repeated with workload labels. Never sum those rows.
        reading = (fraction * 100, labels.get('GPU_I_PROFILE'))
        values[key] = reading if values.get(key, reading) == reading else None
    return values


class DCGMExporter:
    """Read the workstation's existing loopback exporter on demand, once per hardware snapshot."""
    def __init__(self):
        self.retry_at = 0
        self.values = None

    @staticmethod
    def fetch():
        from http.client import HTTPConnection
        # Fixed loopback destination, no environment proxies, redirects or credentials.
        connection = HTTPConnection('127.0.0.1', 9400, timeout=0.2)
        limit = 2 * 1024 * 1024
        deadline = time.monotonic() + 0.2
        try:
            connection.request('GET', '/metrics', headers={'Accept': 'text/plain', 'Connection': 'close'})
            with connection.getresponse() as response:
                if response.status != 200:
                    return {}
                data = bytearray()
                while len(data) <= limit and time.monotonic() < deadline:
                    chunk = response.read1(65536)
                    if not chunk:
                        break
                    data.extend(chunk)
                else:
                    return {}
                if response.length:
                    return {}
                return dcgm_activity(data.decode('utf-8'))
        finally:
            connection.close()

    def lookup(self, parent, row, gi, ci, whole):
        if self.values is None:
            if time.monotonic() < self.retry_at:
                return None
            self.values = optional(self.fetch) or {}
            if not self.values:
                self.retry_at = time.monotonic() + 60
        # An exact MIG UUID or a physical UUID plus NVML GI/CI IDs identifies a device.
        # The sparse NVML enumeration index and the DCGM GPU ordinal are not IDs.
        keys = [(row['uuid'], None, None)]
        if gi is not None:
            if ci is not None:
                keys.append((row['uuid'], gi, ci))
            keys.append((row['uuid'], gi, None))
            if parent and parent.startswith('GPU-'):
                if ci is not None:
                    keys.append((parent, gi, ci))
                if whole:
                    keys.append((parent, gi, None))
        for key in keys:
            if key in self.values:
                reading = self.values[key]
                if not reading:
                    return None
                percent, profile = reading
                if profile and row['profile'] and profile.lower() != row['profile'].lower().split('c.')[-1]:
                    return None
                return percent
        return None


def mig_location(nv, instance, profile):
    gi = optional(lambda: nv.nvmlDeviceGetGpuInstanceId(instance))
    ci = optional(lambda: nv.nvmlDeviceGetComputeInstanceId(instance))
    attrs = optional(lambda: nv.nvmlDeviceGetAttributes(instance))
    gpu = getattr(attrs, 'gpuInstanceSliceCount', None)
    compute = getattr(attrs, 'computeInstanceSliceCount', None)
    if not (type(gpu) is int and type(compute) is int and 0 < compute <= gpu):
        # Names use [<CI slices>c.]<GI slices>g.<memory>gb, never a VRAM fraction.
        match = re.match(r'(?:(\d+)c\.)?(\d+)g\.', profile or '', re.I)
        gpu = int(match[2]) if match else None
        compute = int(match[1]) if match and match[1] else gpu
    return (gi if type(gi) is int and 0 <= gi < 2 ** 32 - 1 else None,
            ci if type(ci) is int and 0 <= ci < 2 ** 32 - 1 else None, gpu, compute)


def mig_utilization(nv, handle, parent, instances, locations, complete, exporter):
    for row, (gi, ci, gpu, compute) in zip(instances, locations):
        if row['utilization_percent'] is None:
            # A GPU instance can contain more than one compute instance. Do not
            # repeat its shared activity on each child or on a partially visible GI.
            whole = complete and gpu and gpu == compute and sum(loc[0] == gi for loc in locations) == 1
            value = exporter.lookup(parent, row, gi, ci, whole)
            if value is not None:
                row.update(utilization_percent=value, utilization_source='dcgm')
    if not complete or len({row['uuid'] for row in instances}) != len(instances):
        return None
    weighted, covered = 0.0, 0
    for row, (_, _, gpu, compute) in zip(instances, locations):
        if row['utilization_percent'] is None or not compute or not 0 < compute <= gpu:
            return None
        covered += compute
        weighted += row['utilization_percent'] * compute
    # Estimate the physical equivalent only with full, confirmed coverage.
    # The one-slice profile gives the GPU's capacity, independent of visible partitions.
    profile = optional(lambda: nv.nvmlDeviceGetGpuInstanceProfileInfo(handle, nv.NVML_GPU_INSTANCE_PROFILE_1_SLICE))
    if profile is None:
        profile = optional(lambda: nv.nvmlDeviceGetGpuInstanceProfileInfo(handle, nv.NVML_GPU_INSTANCE_PROFILE_1_SLICE, 1))
    if getattr(profile, 'sliceCount', None) == 1 and getattr(profile, 'instanceCount', None) == covered:
        return gpu_metric(weighted / covered)
    return None


def mig_instances(nv, handle, assignments, gpm=None, exporter=None, parent=None):
    if not hasattr(nv, 'nvmlDeviceGetMigMode'):
        return dict(mig_status='unsupported')
    try:
        if not nv.nvmlDeviceGetMigMode(handle)[0]:
            return dict(mig_status='unsupported')
        count = nv.nvmlDeviceGetMaxMigDeviceCount(handle)
    except Exception as error:
        unsupported = isinstance(error, getattr(nv, 'NVMLError_NotSupported', ()))
        return dict(mig_status='unsupported' if unsupported else 'unavailable')
    instances, locations, failed = [], [], False
    for index in range(count):
        try:
            instance = nv.nvmlDeviceGetMigDeviceHandleByIndex(handle, index)
        except Exception as error:
            # Slot indices may be sparse. Only NOT_FOUND confirms a free slot.
            if not isinstance(error, getattr(nv, 'NVMLError_NotFound', ())):
                failed = True
            continue
        uuid = optional(lambda: nvml_text(nv.nvmlDeviceGetUUID(instance)))
        if not uuid or not uuid.startswith('MIG-'):
            failed = True
            continue
        name = optional(lambda: nvml_text(nv.nvmlDeviceGetName(instance)))
        profile = re.search(r'\b(?:\d+c\.)?\d+g\.\d+gb(?:\+\w+)?', name or '', re.I)
        metrics = device_metrics(nv, instance)
        if gpm and metrics['utilization_percent'] is None:
            metrics['utilization_percent'] = gpm.measure(nv, instance, uuid, 'NVML_GPM_METRIC_GRAPHICS_UTIL')
            if metrics['utilization_percent'] is not None:
                metrics['utilization_source'] = 'gpm'
        instances.append(dict(uuid=uuid, index=index, profile=profile.group() if profile else None,
                              assignment=assignments.get(uuid), **metrics))
        if exporter:
            locations.append(mig_location(nv, instance, instances[-1]['profile']))
    if failed and not instances:
        return dict(mig_status='unavailable')
    result = dict(mig_status='partial' if failed else 'ok', mig=instances)
    if exporter and instances:
        estimate = mig_utilization(nv, handle, parent, instances, locations, not failed, exporter)
        if estimate is not None:
            result['mig_weighted_utilization_percent'] = estimate
    return result


class GPUSampler:
    def __init__(self):
        self.gpm = GPM()
        self.exporter = DCGMExporter()
        self.nvml = None
        self.handles = []
        self.metadata = []
        self.error = None
        self.next_retry = 0
        self.initialize()

    def initialize(self):
        self.next_retry = time.monotonic() + 60
        try:
            # Pick up scripts/install-gpu.sh even on a retry in a running session.
            packages = os.path.expanduser('~/.local/share/ai-usage-system-monitor/python')
            if packages not in sys.path and os.path.isdir(packages):
                sys.path.insert(0, packages)
            import pynvml as nv
            nv.nvmlInit()
            self.nvml = nv
            self.handles = [nv.nvmlDeviceGetHandleByIndex(i) for i in range(nv.nvmlDeviceGetCount())]
            self.metadata = []
            for i, handle in enumerate(self.handles):
                self.metadata.append(dict(index=i,
                    uuid=optional(lambda: nvml_text(nv.nvmlDeviceGetUUID(handle))) or 'gpu-'+str(i),
                    name=optional(lambda: nvml_text(nv.nvmlDeviceGetName(handle))) or 'NVIDIA GPU'))
            self.error = None
        except Exception as error:
            if isinstance(error, ImportError) and error.name == 'pynvml':
                self.error = 'MissingPynvml'
            else:
                self.error = type(error).__name__
            self.close()
            self.handles = []
            self.metadata = []

    def read(self, processes=None, slurm=None):
        self.gpm.warming = False
        self.exporter.values = None
        if (self.nvml is None or self.error) and time.monotonic() >= self.next_retry:
            self.close()
            self.initialize()
        if self.nvml is None:
            return []
        result, errors = [], []
        nv = self.nvml
        for i, handle in enumerate(self.handles):
            metadata = dict(self.metadata[i], **device_metrics(nv, handle))
            if metadata['memory_total_bytes'] is None and metadata['memory_used_bytes'] is None:
                errors.append('GPU %d: memory unavailable' % i)
            if processes is not None:
                metadata.update(processes.processes(nv, handle))
            elif slurm is not None:
                if metadata['utilization_percent'] is None:
                    # Parent graphics activity may exclude MIG workloads. Report
                    # physical SM activity separately from per-instance busy time.
                    metadata['sm_utilization_percent'] = self.gpm.measure(
                        nv, handle, metadata['uuid'], 'NVML_GPM_METRIC_SM_UTIL')
                metadata.update(mig_instances(nv, handle, slurm.assignments, self.gpm, self.exporter, metadata['uuid']))
            result.append(metadata)
        self.gpm.finish(nv)
        self.error = ' | '.join(errors)[:480] or None
        return result

    def close(self):
        if self.nvml:
            self.gpm.active.clear()
            self.gpm.finish(self.nvml)
            try:
                self.nvml.nvmlShutdown()
            except Exception:
                pass
            self.nvml = None


def run():
    interval, sequence = 10.0, 0
    kind, watches, slurm = None, [], None
    linux = platform.system() == 'Linux'
    old = linux_cpu() if linux else None
    gpu = GPUSampler()
    temperature = CPUTemperatureSampler()
    model, hostname, system = cpu_name(), platform.node(), platform.system()
    next_at = time.monotonic() + 1
    pending = bytearray()
    running = True
    emit(dict(protocol_version=VERSION, type='hello', os=system, hostname=hostname,
              gpu_backend='nvml' if gpu.nvml else 'unavailable', gpu_error=gpu.error))
    try:
        while running:
            timeout = max(0, next_at-time.monotonic())
            if slurm and slurm.pending is not None:
                timeout = min(0.1, timeout)
            ready, _, _ = select.select([sys.stdin.fileno()], [], [], timeout)
            if ready:
                # TextIOWrapper may read ahead beyond the kernel's ready bytes.
                # Own the raw byte buffer and drain every complete JSONL command.
                chunk = os.read(sys.stdin.fileno(), 65536)
                if not chunk:
                    break
                pending.extend(chunk)
                if len(pending) > 100000:
                    pending.clear()
                    emit(dict(protocol_version=VERSION, type='error', message='command too large'))
                while b'\n' in pending:
                    line, _, remaining = pending.partition(b'\n')
                    pending[:] = remaining
                    try:
                        command = json.loads(line)
                        if not isinstance(command, dict):
                            raise ValueError('invalid command')
                        action = command.get('command')
                        if 'slurm_user' in command and action != 'configure':
                            raise ValueError
                        if action == 'shutdown':
                            running = False
                            break
                        if action == 'set_interval':
                            if type(command['seconds']) not in (int, float):
                                raise ValueError
                            seconds = float(command['seconds'])
                            if not math.isfinite(seconds) or not 1 <= seconds <= 3600:
                                raise ValueError('invalid interval')
                            interval = seconds
                            deadline = time.monotonic() + interval
                            next_at = min(next_at, deadline) if sequence == 0 else deadline
                            emit(dict(protocol_version=VERSION, type='ack', command='set_interval', seconds=interval))
                        elif action == 'configure':
                            mode, watches, user = configuration(command)
                            if mode != kind or (slurm and slurm.user != user):
                                kind = mode
                                # Never reuse cached jobs, assignments or an in-flight
                                # reply across a role or Slurm account change.
                                slurm = Slurm(user) if kind == 'workstation' else None
                            emit(dict(protocol_version=VERSION, type='ack', command=action, kind=kind))
                        elif action == 'slurm' and slurm:
                            slurm.request()
                            emit(dict(protocol_version=VERSION, type='ack', command=action))
                        elif action == 'refresh':
                            reload_jobs = command.get('slurm', True)
                            if not isinstance(reload_jobs, bool):
                                raise ValueError
                            if slurm and reload_jobs:
                                slurm.request(explicit=True)
                            next_at = time.monotonic()
                        else:
                            raise ValueError('unknown command')
                    except (ValueError, KeyError, TypeError, OverflowError, RecursionError):
                        emit(dict(protocol_version=VERSION, type='error', message='invalid command'))
            if not running:
                break
            jobs_ready = slurm and slurm.poll()
            if not jobs_ready and time.monotonic() < next_at:
                continue
            current = linux_cpu() if linux else None
            usage, cores = cpu_rates(old, current)
            old = current
            sequence += 1
            processes = ProcessSampler() if linux and kind == 'desktop' else None
            gpus = gpu.read(processes, slurm)
            extra = {}
            if processes:
                extra['boot_id'] = processes.boot_id
                extra['watch_results'] = [dict(watch, status=processes.observe(watch)) for watch in watches]
            if slurm and slurm.result:
                extra['slurm'] = slurm.snapshot()
            emit(dict(protocol_version=VERSION, type='snapshot', sequence=sequence,
                timestamp=datetime.now(timezone.utc).isoformat(), host=dict(hostname=hostname, os=system),
                cpu=dict(model=model, usage_percent=usage, temperature_c=temperature.read() if linux else None, logical_core_usage=cores),
                ram=linux_ram() if linux else None, gpus=gpus,
                gpu_backend='nvml' if gpu.nvml else 'unavailable', gpu_error=gpu.error,
                gpu_detected_count=len(gpu.handles), errors=[gpu.error] if gpu.error else [], **extra))
            # Prime newly discovered counters once, then use the ordinary interval.
            next_at = time.monotonic() + (0.25 if gpu.gpm.warming else interval)
    finally:
        gpu.close()

if __name__ == '__main__':
    try:
        run()
    except Exception:
        emit(dict(protocol_version=VERSION, type='error', message='collector failure'))
        sys.exit(1)
