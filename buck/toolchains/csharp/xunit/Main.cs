// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

using System.Reflection;
using Xunit.Runners;

/// <summary>
/// The entry point `depot.csharp.xunit_test` compiles into a test assembly:
/// runs the xunit v2 tests in this very program and exits 0 if all passed,
/// 1 if any failed and 2 if there was nothing to run.
///
/// Each argument is a substring of the test names to run; a test runs if it
/// matches any of them, and with no arguments they all do.
///
/// A test that throws an exception whose message starts with
/// `$XunitDynamicSkip$` is skipped, not failed. xunit v2 leaves that
/// convention to its runners.
/// </summary>
internal static class XunitMain
{
    private const string DynamicSkip = "$XunitDynamicSkip$";

    private static int Main(string[] filters)
    {
        object gate = new();
        using ManualResetEventSlim finished = new();
        ExecutionCompleteInfo? result = null;
        int errors = 0;
        int dynamicSkips = 0;

        using (AssemblyRunner runner = AssemblyRunner.WithoutAppDomain(Assembly.GetExecutingAssembly().Location))
        {
            if (filters.Length != 0)
            {
                runner.TestCaseFilter = test =>
                    filters.Any(filter => test.DisplayName.Contains(filter, StringComparison.Ordinal));
            }

            // Fixture and class cleanup failures, which belong to no test.
            runner.OnErrorMessage = info =>
            {
                lock (gate)
                {
                    errors++;
                    Console.WriteLine($"ERROR ({info.MesssageType}) {info.ExceptionType}: {info.ExceptionMessage}");
                    Console.WriteLine(info.ExceptionStackTrace);
                }
            };
            runner.OnTestFailed = info =>
            {
                lock (gate)
                {
                    if (info.ExceptionMessage?.StartsWith(DynamicSkip, StringComparison.Ordinal) == true)
                    {
                        dynamicSkips++;
                        Console.WriteLine($"SKIP {info.TestDisplayName}: {info.ExceptionMessage[DynamicSkip.Length..]}");
                        return;
                    }
                    Console.WriteLine($"FAIL {info.TestDisplayName} ({info.ExecutionTime:F3}s)");
                    Console.WriteLine($"{info.ExceptionType}: {info.ExceptionMessage}");
                    Console.WriteLine(info.ExceptionStackTrace);
                    if (!string.IsNullOrEmpty(info.Output))
                    {
                        Console.WriteLine(info.Output);
                    }
                }
            };
            runner.OnTestSkipped = info =>
            {
                lock (gate)
                {
                    Console.WriteLine($"SKIP {info.TestDisplayName}: {info.SkipReason}");
                }
            };
            runner.OnExecutionComplete = info =>
            {
                result = info;
                finished.Set();
            };

            runner.Start(new AssemblyRunnerStartOptions());
            finished.Wait();

            // The runner refuses to be disposed until it has gone idle, which
            // is just after it reports completion.
            SpinWait.SpinUntil(() => runner.Status == AssemblyRunnerStatus.Idle);
        }

        int failed = result!.TestsFailed - dynamicSkips;
        int skipped = result.TestsSkipped + dynamicSkips;
        int passed = result.TotalTests - failed - skipped;
        Console.WriteLine(
            $"{passed} passed, {failed} failed, {skipped} skipped, " +
            $"{errors} errors in {result.ExecutionTime:F1}s of test time");
        if (result.TotalTests == 0)
        {
            Console.WriteLine("no tests to run");
            return 2;
        }
        return failed == 0 && errors == 0 ? 0 : 1;
    }
}
