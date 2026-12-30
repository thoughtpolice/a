// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

using Xunit;

public class XunitTests
{
    [Theory]
    [InlineData(1, 2, 3)]
    [InlineData(2, 2, 4)]
    public void TheoriesGetTheirData(int a, int b, int sum) => Assert.Equal(sum, a + b);

    [Fact(Skip = "skipped tests do not run")]
    public void StaticSkip() => Assert.Fail("ran a skipped test");

    [Fact]
    public void DynamicSkip() => throw new Exception("$XunitDynamicSkip$skipped at run time");
}
