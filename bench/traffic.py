"""Event model of aligned W4A8 direct jobs. Run with python3 -m bench.traffic."""
import csv
from collections import deque
from dataclasses import asdict

from bench.diagnose import Build, Job, OUT, run


def model(job, rows=16, *, reuse="none", overlap=False, converters=16, skip=True):
    """Default 8/1 queues, 16 read IDs and 24 write credits, ordered profile memory.

    Optional reuse assumes an ideal command-local store with enough ports and
    space to keep an A panel, all B, or both. Consecutive hits cost one scheduler
    clock per pair. Overlap assumes independent metadata and output capacity.
    """
    if job.split_a or job.split_c:
        raise ValueError("Only aligned profiles are modeled")
    if reuse not in ("none", "A", "B", "AB") or converters not in (16, 32, 64, 128, 256):
        raise ValueError("Invalid panel selection or converter count")
    mt, nt, kt = ((v + 15)//16 for v in (job.m, job.n, job.k))
    rstep, wstep = job.read_gap + 1, job.write_gap + 1
    # Slots are reserved one clock before AR. A slot freed by pop can
    # be reserved on the following clock. At most two IDs per slot.
    pops = deque([-1]*8, maxlen=8)
    a_ready, b_ready = {}, {}
    ar, r, ready = 3, -rstep, 0
    w, credits = -wstep, deque([0]*24, maxlen=24)
    reads = issue = input_wait = output_wait = 0
    packing = 256//converters if job.packed else 0
    drain = 5 + packing
    for i in range(mt):
        groups = ((min(16, job.m - i*16) + rows - 1)//rows if skip else 16//rows)
        for j in range(nt):
            for k in range(kt):
                ar = max(ar, pops[0]+2)
                fill = ar
                for beats, cache, key, keep in ((4, a_ready, k, "A" in reuse and j > 0),
                                                (2, b_ready, (j,k), "B" in reuse and i > 0)):
                    if not keep:
                        r = max(ar+1+job.read_delay, r+rstep) + (beats-1)*rstep
                        reads += beats
                        cache[key] = r+1
                        ar += 1
                    fill = max(fill, cache[key])
                if "A" in reuse and j and "B" in reuse and i:
                    ar += 1
                pop = max(fill, ready)
                if ready:
                    input_wait += pop - ready
                else:
                    startup = pop
                pops.append(pop)
                terms = min(16, job.k-k*16)*groups
                issue += terms
                ready = pop + terms
            # A result can replace the previous snapshot on its final W.
            capture = max(ready + drain, w)
            output_wait += capture - ready - drain
            ready = capture - drain if overlap else capture
            launch = capture + 1
            for _ in range(1 if job.packed else 4):
                w = max(launch+1, credits[0]+1, w+wstep) + 3*wstep
                credits.append(w+1+job.write_delay)
                launch = w
    # Final B, fence request, AR, R and completion.
    busy = max(credits[-1]+3+job.read_delay, r+rstep)+1
    unique = kt*(mt*256 + nt*128)
    macs = job.m*job.n*job.k
    return dict(**asdict(job), rows=rows, reuse=reuse, overlap=overlap,
                converters=converters, skip=skip, busy=busy, startup=startup,
                issue=issue, input_wait_total=input_wait, output_wait=output_wait,
                drain=drain*(1 if overlap else mt*nt), tail=busy-capture,
                cache_data_bytes=(256*kt if "A" in reuse else 0) + (128*nt*kt if "B" in reuse else 0),
                operand_bytes=reads*64, redundant_bytes=reads*64-unique,
                output_bytes=mt*nt*(256 if job.packed else 1024),
                lane_pct=round(100*macs/(issue*rows*16), 3), mac_per_clk=round(macs/busy, 3))


def validate():
    tests = [(Build(rows=rows), job) for rows in (1,2,4,8,16)
             for job in (Job(m=1,k=32), Job(m=21,k=35,n=33,packed=True))]
    tests.extend((Build(), Job(17,35,33,**options)) for options in (
        {}, dict(read_delay=64,write_delay=96), dict(read_gap=3), dict(write_gap=3),
        dict(packed=True), dict(packed=True,read_delay=64,write_delay=96)))
    tests.append((Build(), Job(n=128, k=1, write_delay=192)))
    tests.extend((Build(converters=count), Job(17,35,33,packed=True)) for count in (32,64,256))
    tests.extend((Build(a_panel=1), Job(17,35,33,**options)) for options in (
        {}, dict(read_delay=64,write_delay=96), dict(read_gap=3)))
    measured = run([("validate", b, j) for b,j in tests], 3)
    for (build, job), rtl in zip(tests, measured):
        pred = model(job, build.rows, reuse="A" if build.a_panel else "none", converters=build.converters)
        actual = dict(busy=rtl["busy"], startup=rtl["first_issue"]-1,
                      input_wait_total=rtl["input_wait"]+rtl["between_tiles"],
                      output_wait=rtl["output_wait"], issue=rtl["issue"],
                      tail=rtl["tail"], operand_bytes=64*(rtl["reads"]-1),
                      output_bytes=64*rtl["writes"])
        for key, value in actual.items():
            if pred[key] != value:
                raise ValueError(f"{job}, rows={build.rows}: {key} predicted {pred[key]}, got {value}")
    print(f"Matched {len(tests)} direct RTL profiles")


def scenarios():
    for options in ({}, dict(read_delay=64,write_delay=96), dict(read_gap=3), dict(write_gap=3)):
        job = Job(17,35,33,**options)
        for reuse in ("none","A","B","AB"):
            yield model(job, reuse=reuse)
        yield model(job, overlap=True)
        for count in (16,32,64,256):
            yield model(Job(17,35,33,packed=True,**options), converters=count)
    for rows in (1,2,4,8,16):
        for skip in (False, True):
            yield model(Job(m=1,k=32), rows, skip=skip)
        for m,n in ((1,4096),(16,4096),(128,4096),(1,11008),(16,11008)):
            yield model(Job(m,4096,n), rows)
            if rows == 16 and m == 1:
                for reuse in ("none", "A"):
                    yield model(Job(m,4096,n,read_gap=3), rows, reuse=reuse)


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True, parents=True)
    validate()
    path = OUT/"traffic_model.csv"
    with path.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=model(Job()).keys())
        writer.writeheader()
        writer.writerows(scenarios())
    print(f"Wrote {path}")
