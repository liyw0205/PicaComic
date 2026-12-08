const ocrModelBase =
    'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/master';
const ocrModelFiles = [
  (
    'det.onnx',
    4745517,
    'd2a7720d45a54257208b1e13e36a8479894cb74155a5efe29462512d42f49da9',
    '$ocrModelBase/onnx/PP-OCRv4/det/ch_PP-OCRv4_det_mobile.onnx'
  ),
  (
    'rec.onnx',
    16631306,
    '5825fc7ebf84ae7a412be049820b4d86d77620f204a041697b0494669b1742c5',
    '$ocrModelBase/onnx/PP-OCRv5/rec/ch_PP-OCRv5_rec_mobile.onnx'
  ),
  (
    'dict.txt',
    74012,
    'd1979e9f794c464c0d2e0b70a7fe14dd978e9dc644c0e71f14158cdf8342af1b',
    '$ocrModelBase/paddle/PP-OCRv5/rec/ch_PP-OCRv5_rec_mobile/ppocrv5_dict.txt'
  ),
];
