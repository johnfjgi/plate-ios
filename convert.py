"""把 ONNX 模型轉成 Core ML（.mlpackage），讓 iOS App 不需要 onnxruntime。

plate_det.onnx : YOLOv9-t 車牌偵測（end2end），切掉 NMS，輸出 boxes [1,N,4] xyxy 與 scores [1,N,1]
plate_ocr.onnx : fast-plate-ocr CCT，只保留 plate 輸出 [1,10,37]
car_det.onnx   : YOLOv8n COCO，輸出 [1,84,A]
"""
import sys
import numpy as np
import onnx
import onnx.utils
import torch
import coremltools as ct
from onnx2torch import convert


def to_coreml(onnx_path, out_path, in_name, in_shape, outputs=None):
    if outputs:
        cut = onnx_path.replace('.onnx', '_cut.onnx')
        onnx.utils.extract_model(onnx_path, cut, [in_name], outputs)
        onnx_path = cut
    model = onnx.load(onnx_path)
    # 讓輸入一律是 float32（OCR 原本是 uint8，裡面會再 Cast）
    for i in model.graph.input:
        i.type.tensor_type.elem_type = onnx.TensorProto.FLOAT
        dims = i.type.tensor_type.shape.dim
        for d, v in zip(dims, in_shape):
            d.ClearField('dim_param'); d.dim_value = v
    tm = convert(model).eval()
    ex = torch.rand(*in_shape) * (255 if 'ocr' in out_path else 1)
    with torch.no_grad():
        traced = torch.jit.trace(tm, ex, strict=False)
    ml = ct.convert(traced, inputs=[ct.TensorType(name='input', shape=in_shape, dtype=np.float32)],
                    minimum_deployment_target=ct.target.iOS16, convert_to='mlprogram',
                    compute_precision=ct.precision.FLOAT32 if 'ocr' in out_path else ct.precision.FLOAT16)
    ml.save(out_path)
    print('saved', out_path, [o.name for o in ml.get_spec().description.output])
    return tm


if __name__ == '__main__':
    d = sys.argv[1] if len(sys.argv) > 1 else 'Models'
    to_coreml(f'{d}/plate_det.onnx', f'{d}/plate_det.mlpackage', 'images', [1, 3, 384, 384],
              ['/end2end/Squeeze_output_0', '/end2end/ReduceMax_output_0'])
    to_coreml(f'{d}/plate_ocr.onnx', f'{d}/plate_ocr.mlpackage', 'input', [1, 64, 128, 3], ['plate'])
    to_coreml(f'{d}/car_det.onnx', f'{d}/car_det.mlpackage', 'images', [1, 3, 320, 320])
