"""The arrival network. DartArrivalModel.swift runs the same layers in the same order."""
import struct

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F


def block(inputs, outputs, step=1, kernel=3):
    return nn.Sequential(nn.Conv2d(inputs, outputs, kernel, step, 1, bias=False), nn.BatchNorm2d(outputs), nn.ReLU(inplace=True))


class Arrival(nn.Module):
    """After and before RGB, value / 255 - 0.5, to a quarter-size tip map: logit, dx, dy."""

    def __init__(self, widths=(16, 32, 64, 96, 128)):
        super().__init__()
        a, b, c, d, e = widths
        self.d0 = block(6, a, 2, 4)
        self.d1 = nn.Sequential(block(a, b, 2), block(b, b))
        self.d2 = nn.Sequential(block(b, c, 2), block(c, c))
        self.d3 = nn.Sequential(block(c, d, 2), block(d, d))
        self.d4 = nn.Sequential(block(d, e, 2), block(e, e))
        self.l3, self.u3 = nn.Conv2d(e, d, 1), block(d, d)
        self.l2, self.u2 = nn.Conv2d(d, c, 1), block(c, c)
        self.l1, self.u1 = nn.Conv2d(c, b, 1), nn.Sequential(block(b, b), block(b, b))
        self.out = nn.Conv2d(b, 3, 1)
        nn.init.constant_(self.out.bias[:1], -5.0)

    def forward(self, x):
        x1 = self.d1(self.d0(x))
        x2 = self.d2(x1)
        x3 = self.d3(x2)
        x4 = self.d4(x3)
        up = lambda t: F.interpolate(t, scale_factor=2, mode="nearest")
        y = self.u3(up(self.l3(x4)) + x3)
        y = self.u2(up(self.l2(y)) + x2)
        y = self.u1(up(self.l1(y)) + x1)
        return self.out(y)

    def layers(self):
        return [self.d0, self.d1, self.d2, self.d3, self.d4, self.l3, self.u3, self.l2, self.u2, self.l1, self.u1, self.out]


def export(network, path):
    """Fold batch normalisation into the weights and write them as float16."""
    network.eval()
    parts = [m for group in network.layers() for m in group.modules() if isinstance(m, (nn.Conv2d, nn.BatchNorm2d))]
    layers = []
    for part in parts:
        if isinstance(part, nn.Conv2d):
            weight = part.weight.detach().double()
            bias = part.bias.detach().double() if part.bias is not None else torch.zeros(len(weight), dtype=torch.double)
            layers.append([part.kernel_size[0], part.stride[0], weight, bias])
        else:
            gain = part.weight.detach().double() / torch.sqrt(part.running_var.double() + part.eps)
            layers[-1][2] = layers[-1][2] * gain[:, None, None, None]
            layers[-1][3] = (layers[-1][3] - part.running_mean.double()) * gain + part.bias.detach().double()
    with open(path, "wb") as f:
        f.write(b"ARR1" + struct.pack("<I", len(layers)))
        for kernel, step, weight, bias in layers:
            f.write(struct.pack("<4I", kernel, step, weight.shape[1], weight.shape[0]))
            flat = weight.numpy().transpose(0, 2, 3, 1).reshape(len(weight), -1)
            f.write(np.concatenate([flat, bias.numpy()[:, None]], 1).astype("<f2").tobytes())
