#import "System/tpK-system-perf-monitor.h"
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <pthread.h>
#import <stdatomic.h>
#import "Core/tpK-core-manager.h"

typedef struct {
    _Atomic(uint64_t) chatMessages;
    _Atomic(uint64_t) mainLagMaxMs;
    _Atomic(uint64_t) mainLagOver100;
    _Atomic(int64_t) liveChatViews;
    thread_t mainThread;
} TPKPerfCounters;

static TPKPerfCounters s_perf;

void TPKPerfNoteChatMessage(void) {
    atomic_fetch_add(&s_perf.chatMessages, 1);
}

void TPKPerfNoteChatViewAlive(BOOL alive) {
    atomic_fetch_add(&s_perf.liveChatViews, alive ? 1 : -1);
}

static double tpk_perfFootprintMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) {
        return -1;
    }
    return (double)info.phys_footprint / (1024.0 * 1024.0);
}


static void tpk_perfCPU(double *cpuPercent, unsigned *threadCount, NSString **topThreads) {
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t count = 0;
    *cpuPercent = 0;
    *threadCount = 0;
    *topThreads = @"";
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) return;
    double total = 0;
    NSMutableArray<NSArray *> *busy = [NSMutableArray array];
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        thread_extended_info_data_t info;
        mach_msg_type_number_t infoCount = THREAD_EXTENDED_INFO_COUNT;
        if (thread_info(threads[i], THREAD_EXTENDED_INFO, (thread_info_t)&info, &infoCount) == KERN_SUCCESS &&
            !(info.pth_flags & TH_FLAGS_IDLE)) {
            double pct = info.pth_cpu_usage / (double)TH_USAGE_SCALE * 100.0;
            total += pct;
            if (pct >= 3.0) {
                NSString *name = [NSString stringWithUTF8String:info.pth_name] ?: @"";
                if (threads[i] == s_perf.mainThread) name = @"main";
                if (!name.length) {
                    thread_t me = mach_thread_self();
                    BOOL suspended = threads[i] != me &&
                        thread_suspend(threads[i]) == KERN_SUCCESS;
                    mach_port_deallocate(mach_task_self(), me);
                    if (suspended) {
                        char labelCopy[96] = {0};
                        thread_identifier_info_data_t ident;
                        mach_msg_type_number_t identCount = THREAD_IDENTIFIER_INFO_COUNT;
                        if (thread_info(threads[i], THREAD_IDENTIFIER_INFO, (thread_info_t)&ident,
                                        &identCount) == KERN_SUCCESS && ident.dispatch_qaddr) {
                            void *const *qptr = (void *const *)(uintptr_t)ident.dispatch_qaddr;
                            void *queue = qptr ? *qptr : NULL;
                            const char *label = queue
                                ? dispatch_queue_get_label((__bridge dispatch_queue_t)queue) : NULL;
                            if (label) strlcpy(labelCopy, label, sizeof(labelCopy));
                        }
                        thread_resume(threads[i]);
                        if (labelCopy[0]) name = [NSString stringWithUTF8String:labelCopy] ?: @"";
                    }
                }
                [busy addObject:@[@(pct), name.length ? name : @"?"]];
            }
        }
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(thread_t));
    [busy sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [b[0] compare:a[0]];
    }];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSArray *entry in busy) {
        if (parts.count >= 3) break;
        [parts addObject:[NSString stringWithFormat:@"%@:%.0f%%", entry[1], [entry[0] doubleValue]]];
    }
    *cpuPercent = total;
    *threadCount = count;
    *topThreads = [parts componentsJoinedByString:@", "];
}

static NSString *tpk_perfAppState(void) {
    __block UIApplicationState state = UIApplicationStateActive;
    if (NSThread.isMainThread) {
        state = UIApplication.sharedApplication.applicationState;
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            state = UIApplication.sharedApplication.applicationState;
        });
    }
    return state == UIApplicationStateBackground ? @"bg"
         : state == UIApplicationStateInactive ? @"inactive" : @"fg";
}

void TPKPerfMonitorSetup(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (NSThread.isMainThread) s_perf.mainThread = pthread_mach_thread_np(pthread_self());
        dispatch_queue_t queue = dispatch_queue_create("tpk.perf-monitor", DISPATCH_QUEUE_SERIAL);

        dispatch_source_t ping = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(ping, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                                  NSEC_PER_SEC, NSEC_PER_SEC / 10);
        dispatch_source_set_event_handler(ping, ^{
            CFAbsoluteTime sent = CFAbsoluteTimeGetCurrent();
            dispatch_async(dispatch_get_main_queue(), ^{
                uint64_t ms = (uint64_t)((CFAbsoluteTimeGetCurrent() - sent) * 1000.0);
                uint64_t prev = atomic_load(&s_perf.mainLagMaxMs);
                while (ms > prev && !atomic_compare_exchange_weak(&s_perf.mainLagMaxMs, &prev, ms)) {}
                if (ms > 100) atomic_fetch_add(&s_perf.mainLagOver100, 1);
            });
        });
        dispatch_resume(ping);

        dispatch_source_t report = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(report, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC),
                                  15 * NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(report, ^{
            double cpu = 0;
            unsigned threads = 0;
            NSString *top = @"";
            tpk_perfCPU(&cpu, &threads, &top);
            uint64_t lagMax = atomic_exchange(&s_perf.mainLagMaxMs, 0);
            uint64_t lagCount = atomic_exchange(&s_perf.mainLagOver100, 0);
            [[TPKManager sharedManager] log:
                @"[Chat] 📊 perf %@ mem=%.0fMB cpu=%.0f%% threads=%u mainLagMax=%llums lags>100ms=%llu top=[%@]",
                tpk_perfAppState(), tpk_perfFootprintMB(), cpu, threads,
                lagMax, lagCount, top];
        });
        dispatch_resume(report);

        static dispatch_source_t s_ping, s_report;
        s_ping = ping;
        s_report = report;
    });
}
