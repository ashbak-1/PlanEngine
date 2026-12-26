# Notices

PlanEngine is copyright (c) 2026 Ashley Baksa, under the MIT licence in
[LICENSE](LICENSE). It builds on work by others.

## Under the MIT licence

### pymppwriter

<https://github.com/kevinmcaleer/pymppwriter>

`Sources/PlanEngineMPP/MPPWriter.swift` starts from what pymppwriter found out by
opening files in Microsoft Project: that a file made from a blank plan opens when
its rows, counters and view state agree, and which those are.

Copyright (c) 2026 Kevin McAleer

### Microsoft's Project XML schema

<https://github.com/MicrosoftDocs/office-developer-msproject-xml-docs>

`Sources/PlanEngine/MSPDISchema.swift` lists the elements of Project XML in the
order of the schema (`mspdi_pj12.xsd`) printed on these pages. Microsoft licenses
the code on them under the MIT licence.

Copyright (c) Microsoft Corporation

### The licence of both

> MIT License
>
> Permission is hereby granted, free of charge, to any person obtaining a copy
> of this software and associated documentation files (the "Software"), to deal
> in the Software without restriction, including without limitation the rights
> to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
> copies of the Software, and to permit persons to whom the Software is
> furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all
> copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
> IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
> FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
> AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
> LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
> OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
> SOFTWARE.

## Under other terms

- **Microsoft's documentation.** The names, meanings and units of Project XML's
  elements come from the text of the pages above, and most field numbers in
  `Sources/PlanEngineMPP/Fields.swift` from the
  [PjField enumeration](https://github.com/MicrosoftDocs/VBA-Docs/blob/main/api/Project.PjField.md),
  less the number that marks them as a task's or a resource's. Copyright (c)
  Microsoft Corporation, under
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- **Howard Hinnant's [date algorithms](https://howardhinnant.github.io/date_algorithms.html)**
  convert dates in `Sources/PlanEngine/WallTime.swift`. Their author placed them in
  the public domain.

## Trademarks

Microsoft and Microsoft Project are trademarks of the Microsoft group of companies.
PlanEngine is not made, endorsed or supported by Microsoft.
